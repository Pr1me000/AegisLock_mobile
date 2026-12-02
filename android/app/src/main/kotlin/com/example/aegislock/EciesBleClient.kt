package com.example.aegislock

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.PublicKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPublicKeySpec
import java.util.Locale
import java.util.UUID
import android.os.SystemClock
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Android-side ECIES client for AegisLock.
 *
 * Implements (protocole v2, miroir de desktop `src/gatt/ecies_crypto.py`) :
 * - Phase 1: ephemeral P-256 ECDH over GATT
 *     write  TAG(32) || PK_phone(65),  TAG = HMAC-SHA256(psk, "AegisLock-ECIES-v1" || PK_phone)
 *     notify PK_dev(65)
 *     aes_key = HKDF-SHA256(ikm = ECDH, salt = psk, info = PK_phone || PK_dev, 32)
 *   `psk` (32 o) vient du QR d'appairage ([PskStore]) et ne transite jamais en BLE.
 *   L'ancien TOKEN = SHA-256(identifiant) était devinable : le PC v2 le refuse.
 * - Phase 2: AES-256-GCM encryption and returns manufacturerData bytes:
 *     counter(4) || ciphertext || tag(16)
 *
 * Important: private key objects cannot be securely zeroized with the standard Java APIs.
 * This implementation follows best-effort: keys are ephemeral (never persisted) and all
 * byte[] secrets are wiped immediately after use.
 */
class EciesBleClient(private val context: Context) {

    companion object {
        private const val TAG = "AegisECIES"
        // Phase 1 — ECIES key exchange service and characteristic (as per spec).
        val GATT_SERVICE_UUID: UUID = UUID.fromString("bf27730d-860a-4e09-889c-2d8b6a9e0fe8")
        val GATT_CHAR_UUID: UUID    = UUID.fromString("bf27730d-860a-4e09-889c-2d8b6a9e0fe1")
        // Service d'appairage (…0fe7) : second critère de filtrage au re-scan du PC.
        val PAIRING_SERVICE_UUID: UUID = UUID.fromString("bf27730d-860a-4e09-889c-2d8b6a9e0fe7")
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

        private val PHASE1_LABEL = "AegisLock-ECIES-v1".toByteArray(Charsets.US_ASCII)
        private val ENROLL_LABEL = "AegisLock-ENROLL-v1".toByteArray(Charsets.US_ASCII)

        /** TAG Phase 1 = HMAC-SHA256(psk, "AegisLock-ECIES-v1" || PK_phone). */
        fun phase1Tag(psk: ByteArray, pkPhone: ByteArray): ByteArray =
            hmac(psk, PHASE1_LABEL + pkPhone)

        /**
         * Write d'enrôlement Windows (…0fea, 97 o) :
         * PUBKEY(65) || HMAC-SHA256(psk, "AegisLock-ENROLL-v1" || PUBKEY).
         */
        fun buildEnrollPayload(psk: ByteArray, pubKey: ByteArray): ByteArray {
            require(pubKey.size == 65 && pubKey[0] == 0x04.toByte()) { "pubKey SEC1 65 o attendue" }
            return pubKey + hmac(psk, ENROLL_LABEL + pubKey)
        }

        private fun hmac(key: ByteArray, data: ByteArray): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(key, "HmacSHA256"))
            return mac.doFinal(data)
        }

        // Only one GATT key-exchange at a time: concurrent opens to the same device → status=147.
        private val gattSemaphore = java.util.concurrent.Semaphore(1)
        // Exposed so the service can skip scan restarts while GATT is in progress.
        val gattActive = java.util.concurrent.atomic.AtomicBoolean(false)

        // ── Cached ECIES session (perf) ───────────────────────────────────
        // The desktop keeps its derived aes_key alive for the whole app lifetime and
        // accepts any strictly-increasing counter (ecies_server.py / ble.py). So we run
        // Phase 1 (the slow GATT handshake) ONCE, cache the key, and afterwards every
        // command is just an AES-GCM advertisement with an incrementing counter — no GATT.
        // This is exactly the spec's intent: Phase 1 = per session, Phase 2 = per command.
        private val sessionLock = Any()
        @Volatile private var session: EciesSession? = null

        // The PC's session key is in-memory only: if its app restarts, our cached key goes
        // stale and advertisements are silently dropped. Re-running Phase 1 past this age
        // bounds that staleness window. Tune to taste.
        private const val SESSION_TTL_MS = 5 * 60 * 1000L

        /**
         * Drop the cached key so the next command re-runs Phase 1. Call when the pairing
         * changes or the service (re)starts, so a PC-side restart self-heals.
         */
        fun invalidateSession() {
            // Pas de fill(0) ici : invalidateSession() est appelée hors de gattSemaphore
            // et la clé peut être en cours d'usage (chiffrer avec une clé à zéro rendrait
            // le plaintext lisible). La génération empêche aussi une Phase 1 en cours de
            // réinstaller une session dérivée d'une psk effacée.
            synchronized(sessionLock) {
                generation++
                session = null
            }
        }

        // Incrémentée à chaque invalidation (protégée par sessionLock).
        private var generation = 0L
    }

    /** A live ECIES session: derived key + the strictly-monotonic Phase 2 counter. */
    private class EciesSession(
        val deviceAddress: String,
        val pskId: ByteArray,   // SHA-256(psk) : invalide le cache si la psk change
        val aesKey: ByteArray,
        val createdAtMs: Long,
    ) {
        val counter = AtomicInteger(0)
    }

    fun buildEncryptedManufacturerData(
        deviceAddress: String,
        identifier: String,
        command: String,
        payload: String? = null,
        timeoutMs: Long = 12_000L,
    ): ByteArray {
        gattSemaphore.acquire()
        gattActive.set(true)
        try {
        return buildEncryptedManufacturerDataLocked(deviceAddress, identifier, command, payload, timeoutMs)
        } finally {
            gattActive.set(false)
            gattSemaphore.release()
        }
    }

    private fun buildEncryptedManufacturerDataLocked(
        deviceAddress: String,
        identifier: String,
        command: String,
        payload: String? = null,
        timeoutMs: Long = 12_000L,
    ): ByteArray {
        val psk = PskStore.load(context)
            ?: throw IllegalStateException("psk_missing: appairage v2 requis — rescannez le QR du PC")
        val normalizedCmd = command.lowercase(Locale.ROOT)
        // Le PC détruit sa session à chaque verrouillage et la borne à 10 min (anti-rejeu
        // différé, audit desktop 2026-12-01 F-01) : un `unlock` exige donc TOUJOURS une
        // Phase 1 neuve — ce qui prouve aussi que le téléphone est à portée du PC.
        val forceFresh = payload == null && normalizedCmd == "unlock"
        val sess = try {
            // Fast path on a warm session: no GATT, just AES-GCM with the next counter.
            obtainSession(deviceAddress, identifier, psk, timeoutMs, forceFresh)
        } finally {
            zeroize(psk)
        }

        // Strictly-monotonic per session — required for anti-replay AND to never reuse a
        // (key, nonce) pair. A fresh session restarts at 1 safely because its key is new.
        val counter = sess.counter.incrementAndGet()
        val counterBytes = uint32be(counter)
        val iv = counterBytes + ByteArray(8) { 0 }

        val plaintext = if (payload != null) {
            payload.toByteArray(Charsets.UTF_8)
        } else {
            val normalized = command.lowercase(Locale.ROOT)
            when (normalized) {
                "lock" -> "lock"
                "unlock" -> "unlock"
                "ping" -> "ping"
                else -> throw IllegalArgumentException("Unsupported command: $command")
            }.toByteArray(Charsets.UTF_8)
        }

        // aesKey belongs to the live session — zeroized when replaced (under gattSemaphore).
        val cipherAndTag = aes256GcmEncrypt(key = sess.aesKey, iv = iv, plaintext = plaintext)
        if (payload == null && normalizedCmd == "lock") {
            // Le PC va détruire cette session en verrouillant : inutile de la réutiliser
            // (les balises suivantes seraient ignorées jusqu'à l'expiration du cache).
            synchronized(sessionLock) { if (session === sess) session = null }
        }
        return counterBytes + cipherAndTag
    }

    /** Return a warm cached session, or run Phase 1 (slow GATT handshake) to build one. */
    private fun obtainSession(
        deviceAddress: String,
        identifier: String,
        psk: ByteArray,
        timeoutMs: Long,
        forceFresh: Boolean = false,
    ): EciesSession {
        val now = SystemClock.elapsedRealtime()
        val pskId = sha256(psk)
        val (cached, gen) = synchronized(sessionLock) { session to generation }
        if (!forceFresh && cached != null &&
            cached.deviceAddress == deviceAddress &&
            cached.pskId.contentEquals(pskId) &&
            now - cached.createdAtMs < SESSION_TTL_MS
        ) {
            Log.d(TAG, "Reusing cached ECIES session (counter=${cached.counter.get()}) — skipping GATT")
            return cached
        }

        val fresh = performPhase1(deviceAddress, identifier, psk, pskId, timeoutMs)
        synchronized(sessionLock) {
            if (generation == gen) {
                // Sous gattSemaphore : aucune autre construction n'utilise l'ancienne clé.
                session?.let { if (it !== fresh) it.aesKey.fill(0) }
                session = fresh
            }
            // Sinon (psk effacée/changée pendant la Phase 1) : on ne met pas en cache.
        }
        return fresh
    }

    /** Phase 1: ephemeral ECDH over GATT → derive and cache the session aes_key. */
    private fun performPhase1(
        deviceAddress: String,
        identifier: String,
        psk: ByteArray,
        pskId: ByteArray,
        timeoutMs: Long,
    ): EciesSession {
        // Pause background scan: GATT + active scan = radio contention on single-radio devices.
        // Only done here (not for cached sessions) to avoid Android's 5-starts/30s scan rate-limit.
        LockForegroundService.cancelPendingScanRestart()
        LockForegroundService.pauseScanForGatt()
        Thread.sleep(100) // let the OS process stopScan before opening GATT

        // Résout l'adresse COURANTE du PC. Windows fait tourner son adresse BLE (RPA),
        // donc l'adresse mémorisée à l'appairage devient périmée → connexion status=147.
        // On re-scanne brièvement; à défaut on retombe sur l'adresse stockée (no-op sous
        // Linux, où l'adresse de l'adaptateur est stable).
        val device = resolveCurrentDevice(deviceAddress, identifier, 4_000L)

        val keyPair = generateP256KeyPair()
        val pkPhone = encodeUncompressed(keyPair.public)
        // Write Phase 1 v2 : TAG(32) || PK_phone(65) — 97 o comme en v1.
        val phase1Payload = phase1Tag(psk, pkPhone) + pkPhone

        // Retry once on transient GATT failures (e.g. Android error 133).
        var pkDev: ByteArray? = null
        var lastErr: Throwable? = null
        try {
            for (attempt in 0 until 2) {
                try {
                    pkDev = performGattKeyExchange(
                        device = device,
                        phase1Payload = phase1Payload,
                        timeoutMs = timeoutMs,
                    )
                    break
                } catch (e: Exception) {
                    lastErr = e
                    Log.w(TAG, "GATT attempt ${attempt + 1} failed: ${e.message}")
                    if (attempt == 0) Thread.sleep(300) // safeClose already freed the slot; 300ms is enough
                }
            }
            val resolvedPkDev = pkDev ?: throw (lastErr ?: IllegalStateException("GATT key exchange failed"))

            // Give the PC's BLE scanner time to resume after GATT connection teardown.
            // BlueZ briefly pauses its scan duty cycle during link-layer cleanup; advertising
            // too soon puts the first packets in that dead window and the PC misses them.
            Thread.sleep(350)

            val sharedSecret = ecdhP256(keyPair.private, resolvedPkDev)
            try {
                val aesKey = hkdfSha256(ikm = sharedSecret, salt = psk, info = pkPhone + resolvedPkDev, length = 32)
                // Schedule scan restart well after the advertisement window:
                // Dart will start advertising ~200ms from now, for 1500ms → stops at ~1700ms.
                // 2200ms gives a 500ms margin so scan never starts during an active advertisement.
                LockForegroundService.resumeScanAfterGatt(2200)
                return EciesSession(deviceAddress, pskId, aesKey, SystemClock.elapsedRealtime())
            } finally {
                zeroize(sharedSecret)
                // best-effort: let keyPair / private key go out of scope; never persisted.
            }
        } catch (e: Exception) {
            // Phase 1 failed — no advertisement will be sent, restart scan promptly.
            LockForegroundService.resumeScanAfterGatt(400)
            throw e
        }
    }

    private fun generateP256KeyPair(): KeyPair {
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"))
        return kpg.generateKeyPair()
    }

    private fun encodeUncompressed(publicKey: PublicKey): ByteArray {
        val ecPub = publicKey as? ECPublicKey
            ?: throw IllegalArgumentException("Expected ECPublicKey")

        val w = ecPub.w
        val x = bigIntToFixed32(w.affineX.toByteArray())
        val y = bigIntToFixed32(w.affineY.toByteArray())
        return byteArrayOf(0x04) + x + y
    }

    private fun bigIntToFixed32(src: ByteArray): ByteArray {
        // BigInteger.toByteArray() can be 33 bytes with a leading 0x00 sign byte.
        val raw = when {
            src.size == 32 -> src
            src.size == 33 && src[0] == 0.toByte() -> src.copyOfRange(1, 33)
            src.size < 32 -> ByteArray(32 - src.size) { 0 } + src
            else -> throw IllegalArgumentException("Invalid coordinate length: ${src.size}")
        }
        return raw
    }

    private fun sha256(data: ByteArray): ByteArray {
        return MessageDigest.getInstance("SHA-256").digest(data)
    }

    private fun uint32be(value: Int): ByteArray {
        return ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(value).array()
    }

    private fun aes256GcmEncrypt(key: ByteArray, iv: ByteArray, plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        val spec = GCMParameterSpec(128, iv)
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), spec)
        return cipher.doFinal(plaintext) // ciphertext || tag(16)
    }

    private fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        val prk = hmacSha256(key = salt, data = ikm)
        try {
            val hashLen = 32
            val n = (length + hashLen - 1) / hashLen
            if (n > 255) throw IllegalArgumentException("HKDF length too large")

            val okm = ByteArray(length)
            var t = ByteArray(0)
            var offset = 0

            for (i in 1..n) {
                val input = t + info + byteArrayOf(i.toByte())
                t = hmacSha256(key = prk, data = input)

                val toCopy = minOf(hashLen, length - offset)
                System.arraycopy(t, 0, okm, offset, toCopy)
                offset += toCopy
            }

            return okm
        } finally {
            zeroize(prk)
        }
    }

    private fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    private fun ecdhP256(privateKey: PrivateKey, peerUncompressed: ByteArray): ByteArray {
        val peerPublicKey = decodeUncompressedP256PublicKey(peerUncompressed)
        val ka = KeyAgreement.getInstance("ECDH")
        ka.init(privateKey)
        ka.doPhase(peerPublicKey, true)
        return ka.generateSecret()
    }

    private fun decodeUncompressedP256PublicKey(uncompressed: ByteArray): PublicKey {
        require(uncompressed.size == 65) { "PK must be 65 bytes" }
        require(uncompressed[0] == 0x04.toByte()) { "PK must be uncompressed (0x04 prefix)" }

        val x = uncompressed.copyOfRange(1, 33)
        val y = uncompressed.copyOfRange(33, 65)

        val params = AlgorithmParameters.getInstance("EC")
        params.init(ECGenParameterSpec("secp256r1"))
        val ecSpec = params.getParameterSpec(ECParameterSpec::class.java)

        val point = java.security.spec.ECPoint(
            java.math.BigInteger(1, x),
            java.math.BigInteger(1, y),
        )
        val pubSpec = ECPublicKeySpec(point, ecSpec)
        val kf = KeyFactory.getInstance("EC")
        return kf.generatePublic(pubSpec)
    }

    /**
     * Résout l'adresse BLE **courante** du PC par un court re-scan.
     *
     * Le téléphone mémorise l'adresse du PC à l'appairage, mais Windows fait tourner son
     * adresse d'advertising (RPA / serveurs bless séparés), donc l'adresse stockée devient
     * périmée et la connexion échoue (`status=147`). On scanne, on matche par **nom**
     * (== identifier, qui est aussi le nom GATT `AegisLock-<hostname>`) ou par **service
     * UUID** (…0fe8/…0fe7), et on renvoie l'objet `BluetoothDevice` scanné (il porte le bon
     * type d'adresse, public/random).
     *
     * Repli : si rien n'est trouvé dans le délai, on renvoie `getRemoteDevice(fallback)` —
     * comportement d'avant, donc **aucune régression sous Linux** (adresse stable).
     */
    @SuppressLint("MissingPermission")
    private fun resolveCurrentDevice(
        fallbackAddress: String,
        deviceName: String?,
        timeoutMs: Long,
    ): BluetoothDevice {
        val bluetoothManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
        val adapter = bluetoothManager.adapter ?: throw IllegalStateException("Bluetooth adapter unavailable")
        val fallback = adapter.getRemoteDevice(fallbackAddress)
        val scanner = adapter.bluetoothLeScanner ?: return fallback

        val found = AtomicReference<BluetoothDevice?>(null)
        val latch = CountDownLatch(1)

        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val name = result.scanRecord?.deviceName
                    ?: try { result.device.name } catch (_: Throwable) { null }
                val uuids = result.scanRecord?.serviceUuids?.map { it.uuid } ?: emptyList()
                val matchesName = name != null && (name == deviceName || name.startsWith("AegisLock-"))
                val matchesUuid = uuids.contains(GATT_SERVICE_UUID) || uuids.contains(PAIRING_SERVICE_UUID)
                if (matchesName || matchesUuid) {
                    if (found.compareAndSet(null, result.device)) {
                        Log.d(TAG, "Re-scan: PC résolu à ${result.device.address} (name=$name)")
                        latch.countDown()
                    }
                }
            }

            override fun onScanFailed(errorCode: Int) {
                Log.w(TAG, "Re-scan échoué (errorCode=$errorCode) — repli adresse stockée")
                latch.countDown()
            }
        }

        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()

        Log.d(TAG, "Re-scan du PC (name=$deviceName, timeout=${timeoutMs}ms)")
        try {
            // Pas de ScanFilter matériel : on filtre dans le callback (nom + UUID) pour rester
            // robuste à l'absence éventuelle du 128-bit UUID dans l'advert Windows.
            scanner.startScan(null, settings, callback)
        } catch (e: Exception) {
            Log.w(TAG, "startScan a levé (${e.message}) — repli adresse stockée")
            return fallback
        }
        try {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
        } finally {
            try { scanner.stopScan(callback) } catch (_: Throwable) {}
        }
        return found.get() ?: run {
            Log.d(TAG, "Re-scan: PC introuvable, repli sur adresse stockée $fallbackAddress")
            fallback
        }
    }

    @SuppressLint("MissingPermission")
    private fun performGattKeyExchange(
        device: BluetoothDevice,
        phase1Payload: ByteArray,
        timeoutMs: Long,
    ): ByteArray {
        val latch = CountDownLatch(1)
        var resultPkDev: ByteArray? = null
        var failure: Throwable? = null

        val callback = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
                Log.d(TAG, "onConnectionStateChange status=$status newState=$newState")
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failure = IllegalStateException("GATT connection failed (status=$status)")
                    latch.countDown()
                    safeDisconnect(gatt)
                    safeClose(gatt) // free GATT slot immediately so retries don't hit status=147
                    return
                }

                when (newState) {
                    BluetoothGatt.STATE_CONNECTED -> {
                        Log.d(TAG, "Connected — requesting MTU 512")
                        gatt.requestMtu(512)
                    }
                    BluetoothGatt.STATE_DISCONNECTED -> {
                        Log.d(TAG, "Disconnected (resultPkDev=${resultPkDev != null})")
                        if (resultPkDev == null && failure == null) {
                            failure = IllegalStateException("Disconnected before receiving PK_dev")
                        }
                        latch.countDown()
                        safeClose(gatt)
                    }
                }
            }

            override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
                Log.d(TAG, "onMtuChanged mtu=$mtu status=$status — proceeding regardless")
                // Shorten the connection interval so discovery + write + notify round trips
                // complete in ~7.5–15 ms instead of the default ~30–50 ms. Non-fatal if refused.
                try { gatt.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH) } catch (_: Throwable) {}
                // MTU negotiation failure is non-fatal; continue with service discovery.
                gatt.discoverServices()
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
                Log.d(TAG, "onServicesDiscovered status=$status")
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failure = IllegalStateException("Service discovery failed (status=$status)")
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }

                val allServices = gatt.services.map { s ->
                    "${s.uuid} → chars: ${s.characteristics.map { it.uuid }}"
                }
                Log.d(TAG, "Services discovered:\n${allServices.joinToString("\n")}")

                val service = gatt.getService(GATT_SERVICE_UUID)
                val characteristic = service?.getCharacteristic(GATT_CHAR_UUID)

                if (characteristic == null) {
                    failure = IllegalStateException(
                        "AEGIS ECIES characteristic not found.\n" +
                        "Expected service=$GATT_SERVICE_UUID char=$GATT_CHAR_UUID\n" +
                        "Seen: ${allServices.take(8).joinToString(" | ")}"
                    )
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }
                Log.d(TAG, "ECIES characteristic found")

                val notified = gatt.setCharacteristicNotification(characteristic, true)
                if (!notified) {
                    failure = IllegalStateException("setCharacteristicNotification failed")
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }

                val cccd = characteristic.getDescriptor(CCCD_UUID)
                if (cccd == null) {
                    failure = IllegalStateException("CCCD descriptor not found")
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }

                val ok = writeDescriptorCompat(gatt, cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
                if (!ok) {
                    failure = IllegalStateException("writeDescriptor failed")
                    latch.countDown()
                    safeDisconnect(gatt)
                }
            }

            override fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
                Log.d(TAG, "onDescriptorWrite status=$status char=${descriptor.characteristic.uuid}")
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failure = IllegalStateException("Descriptor write failed (status=$status)")
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }

                val characteristic = descriptor.characteristic
                if (characteristic.uuid != GATT_CHAR_UUID) return

                Log.d(TAG, "Writing TAG(32)||PK_phone(65) = 97 bytes")
                val payload = phase1Payload // 32 + 65 = 97
                characteristic.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT

                val ok = writeCharacteristicCompat(gatt, characteristic, payload)
                if (!ok) {
                    failure = IllegalStateException("Characteristic write failed (writeCharacteristic returned false)")
                    latch.countDown()
                    safeDisconnect(gatt)
                }
            }

            override fun onCharacteristicWrite(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                status: Int,
            ) {
                Log.d(TAG, "onCharacteristicWrite status=$status")
                if (characteristic.uuid != GATT_CHAR_UUID) return
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failure = IllegalStateException("TAG||PK_phone write failed (status=$status)")
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }
                Log.d(TAG, "Write confirmed — waiting for PK_dev notify")
            }

            @Deprecated("Deprecated in API 33")
            override fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
                handleNotify(gatt, characteristic, characteristic.value)
            }

            override fun onCharacteristicChanged(
                gatt: BluetoothGatt,
                characteristic: BluetoothGattCharacteristic,
                value: ByteArray,
            ) {
                handleNotify(gatt, characteristic, value)
            }

            private fun handleNotify(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
                Log.d(TAG, "onCharacteristicChanged uuid=${characteristic.uuid} len=${value.size}")
                if (characteristic.uuid != GATT_CHAR_UUID) return
                if (value.size != 65 || value[0] != 0x04.toByte()) {
                    failure = IllegalStateException(
                        "Invalid PK_dev received (len=${value.size}, first=0x${value.firstOrNull()?.toString(16) ?: "?"})"
                    )
                    latch.countDown()
                    safeDisconnect(gatt)
                    return
                }

                Log.d(TAG, "PK_dev received (65 bytes) — ECIES Phase 1 complete")
                resultPkDev = value.copyOf()
                latch.countDown()
                safeDisconnect(gatt)
            }
        }

        // connectGatt MUST be called from a thread with a Looper (main thread).
        // Calling from a background executor thread causes callbacks to never fire on some devices.
        val gattRef = AtomicReference<BluetoothGatt?>()
        val connectLatch = CountDownLatch(1)
        Handler(Looper.getMainLooper()).post {
            Log.d(TAG, "Connecting GATT to ${device.address}")
            gattRef.set(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE)
                } else {
                    @Suppress("DEPRECATION")
                    device.connectGatt(context, false, callback)
                }
            )
            connectLatch.countDown()
        }
        connectLatch.await(2, TimeUnit.SECONDS)
        val gatt = gattRef.get() ?: throw IllegalStateException("connectGatt returned null")

        try {
            val completed = latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            if (!completed) {
                throw IllegalStateException("Timeout waiting for PK_dev")
            }
            failure?.let { throw it }
            return resultPkDev ?: throw IllegalStateException("PK_dev missing")
        } finally {
            safeDisconnect(gatt)
            safeClose(gatt)
        }
    }

    private fun writeDescriptorCompat(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, value: ByteArray): Boolean {
        return if (Build.VERSION.SDK_INT >= 33) {
            gatt.writeDescriptor(descriptor, value) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION")
            run {
                descriptor.value = value
                gatt.writeDescriptor(descriptor)
            }
        }
    }

    private fun writeCharacteristicCompat(
        gatt: BluetoothGatt,
        characteristic: BluetoothGattCharacteristic,
        value: ByteArray,
    ): Boolean {
        return if (Build.VERSION.SDK_INT >= 33) {
            gatt.writeCharacteristic(
                characteristic,
                value,
                BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT,
            ) == BluetoothStatusCodes.SUCCESS
        } else {
            @Suppress("DEPRECATION")
            run {
                characteristic.value = value
                gatt.writeCharacteristic(characteristic)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun safeDisconnect(gatt: BluetoothGatt?) {
        try {
            gatt?.disconnect()
        } catch (_: Throwable) {
        }
    }

    private fun safeClose(gatt: BluetoothGatt?) {
        try {
            gatt?.close()
        } catch (_: Throwable) {
        }
    }

    private fun zeroize(bytes: ByteArray) {
        bytes.fill(0)
    }
}
