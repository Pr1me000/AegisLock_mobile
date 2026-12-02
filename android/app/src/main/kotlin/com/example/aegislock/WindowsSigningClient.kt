package com.example.aegislock

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

/**
 * Android-side ECDSA signing client for the AegisLock **Windows** unlock protocol.
 *
 * Mirrors `docs/crypto/cryptographie-mobile.md` §6 to the letter:
 * - A **persistent** P-256 (secp256r1) key pair lives in the AndroidKeyStore under the
 *   alias `aegislock_signing`. The private key never leaves the Keystore.
 * - The key requires user authentication (biometric) for **every** signature
 *   (`setUserAuthenticationRequired(true)`), bound to a single use through a
 *   `BiometricPrompt.CryptoObject` — the prompt is driven by [MainActivity].
 * - Challenge-response: the PC sends a 32-byte nonce, the phone returns
 *   `ECDSA-SHA256("AegisLock-UNLOCK-v1" || nonce)` serialized as raw **r || s, 64 bytes**
 *   (no DER/ASN.1). Le label (séparation de domaine, protocole v2) garantit que la clé
 *   ne signe jamais 32 octets arbitraires choisis par un tiers ; le PC refuse une
 *   signature sur le nonce brut (desktop `challenge.signed_message`).
 *
 * BLE transport (out of scope for this class — it only produces/consumes raw bytes):
 * implemented in Dart over `flutter_blue_plus` against the now-frozen Windows GATT
 * UUIDs (service `…0fe9`, enrollment `…0fea`, nonce `…0feb`, signature `…0fec`).
 * Enrollment ([exportPublicKey] → `…0fea`) lives in `lib/screens/pairing.dart`; the
 * unlock challenge-response (`…0feb` → sign → `…0fec`) in `lib/windows_unlock_service.dart`.
 * See DESKTOP_INTERACTIONS.md §Windows.
 */
class WindowsSigningClient(@Suppress("unused") private val context: Context) {

    companion object {
        /** Keystore alias for the persistent signing key (spec §2). */
        const val KEY_ALIAS = "aegislock_signing"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        /** The PC challenge nonce is exactly 32 bytes (chiffrement_windows.md). */
        private const val CHALLENGE_NONCE_LEN = 32
        /** Préfixe signé avant le nonce (desktop `UNLOCK_SIGN_LABEL`). */
        val UNLOCK_SIGN_LABEL: ByteArray = "AegisLock-UNLOCK-v1".toByteArray(Charsets.US_ASCII)
    }

    /** True once [provisionSigningKey] has created the persistent key pair. */
    fun isProvisioned(): Boolean {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        return ks.containsAlias(KEY_ALIAS)
    }

    /**
     * Create the persistent ECDSA P-256 signing key in the AndroidKeyStore (idempotent).
     * Returns the public key as 65 raw bytes (SEC1 uncompressed: `0x04 || X || Y`).
     */
    fun provisionSigningKey(): ByteArray {
        if (isProvisioned()) return exportPublicKey()

        val kpg = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, ANDROID_KEYSTORE)
        val builder = KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            // Require user auth (biometric) on every Signature.sign().
            .setUserAuthenticationRequired(true)
            // Adding a new fingerprint invalidates the key — defends against a thief
            // enrolling their own biometric (spec §6).
            .setInvalidatedByBiometricEnrollment(true)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // API 30+: exact spec form — per-use auth (timeout 0) restricted to strong biometrics.
            builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        }
        // API 24–29: setUserAuthenticationRequired(true) without a validity duration already
        // means auth-bound-to-operation, enforced through the CryptoObject in MainActivity.

        kpg.initialize(builder.build())
        kpg.generateKeyPair()
        return exportPublicKey()
    }

    /**
     * Public key of the persistent signing pair, SEC1 uncompressed (65 bytes: `0x04 || X || Y`).
     * This is the value the PC stores as `pubkey.bin` during Windows enrollment.
     */
    fun exportPublicKey(): ByteArray {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val cert = ks.getCertificate(KEY_ALIAS)
            ?: throw IllegalStateException("Signing key not provisioned (alias=$KEY_ALIAS)")
        val ecPub = cert.publicKey as? ECPublicKey
            ?: throw IllegalStateException("Stored key is not an ECPublicKey")
        return encodeUncompressed(ecPub)
    }

    /**
     * Build a [Signature] initialized for signing with the persistent private key.
     * The caller MUST wrap this in a `BiometricPrompt.CryptoObject` and only complete it
     * via [completeSignature] after a successful biometric authentication — otherwise
     * `sign()` throws `UserNotAuthenticatedException`.
     */
    fun prepareSignature(): Signature {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val privateKey = ks.getKey(KEY_ALIAS, null) as? PrivateKey
            ?: throw IllegalStateException("Signing key not provisioned (alias=$KEY_ALIAS)")
        return Signature.getInstance("SHA256withECDSA").apply { initSign(privateKey) }
    }

    /**
     * Finish a biometric-unlocked [signature] over the PC challenge [nonce].
     * Returns the signature as raw **r || s (64 bytes)** as required by the PC's
     * `BCryptVerifySignature` (spec §6 / non-negotiable #10).
     */
    fun completeSignature(signature: Signature, nonce: ByteArray): ByteArray {
        require(nonce.size == CHALLENGE_NONCE_LEN) {
            "Challenge nonce must be $CHALLENGE_NONCE_LEN bytes (got ${nonce.size})"
        }
        signature.update(UNLOCK_SIGN_LABEL)
        signature.update(nonce)
        val der = signature.sign() // ASN.1 DER SEQUENCE { INTEGER r, INTEGER s }
        return derToRawRS(der)
    }

    /**
     * Convert a DER-encoded ECDSA signature to fixed-width raw `r || s` (64 bytes).
     * Implemented manually to avoid a BouncyCastle dependency (spec §10.2 allows either).
     */
    fun derToRawRS(der: ByteArray): ByteArray {
        var idx = 0
        require(der.size >= 8 && unsigned(der[idx]) == 0x30) { "Invalid DER: missing SEQUENCE" }
        idx++
        idx = afterLength(der, idx) // skip sequence length

        require(unsigned(der[idx]) == 0x02) { "Invalid DER: missing INTEGER r" }
        idx++
        val rLen = readLength(der, idx)
        idx = afterLength(der, idx)
        val r = der.copyOfRange(idx, idx + rLen)
        idx += rLen

        require(unsigned(der[idx]) == 0x02) { "Invalid DER: missing INTEGER s" }
        idx++
        val sLen = readLength(der, idx)
        idx = afterLength(der, idx)
        val s = der.copyOfRange(idx, idx + sLen)

        return toFixed32(r) + toFixed32(s)
    }

    // ── helpers ──────────────────────────────────────────────────────────────

    private fun encodeUncompressed(ecPub: ECPublicKey): ByteArray {
        val w = ecPub.w
        val x = toFixed32(w.affineX.toByteArray())
        val y = toFixed32(w.affineY.toByteArray())
        return byteArrayOf(0x04) + x + y
    }

    /** Strip a leading sign/zero byte (if any) and left-pad to 32 bytes. */
    private fun toFixed32(src: ByteArray): ByteArray {
        var start = 0
        while (start < src.size - 1 && src[start] == 0.toByte()) start++
        val trimmed = src.copyOfRange(start, src.size)
        require(trimmed.size <= 32) { "Integer too large for P-256 (${trimmed.size} bytes)" }
        return ByteArray(32 - trimmed.size) + trimmed
    }

    private fun unsigned(b: Byte): Int = b.toInt() and 0xFF

    /** Length value of a DER element whose length byte starts at [idx]. */
    private fun readLength(der: ByteArray, idx: Int): Int {
        val first = unsigned(der[idx])
        if (first < 0x80) return first
        val numBytes = first and 0x7F
        require(numBytes in 1..4) { "Unsupported DER length encoding" }
        var len = 0
        for (i in 1..numBytes) len = (len shl 8) or unsigned(der[idx + i])
        return len
    }

    /** Index of the first content byte following the length field that starts at [idx]. */
    private fun afterLength(der: ByteArray, idx: Int): Int {
        val first = unsigned(der[idx])
        return if (first < 0x80) idx + 1 else idx + 1 + (first and 0x7F)
    }
}
