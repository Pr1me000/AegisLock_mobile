package com.example.aegislock

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.AdvertisingSet
import android.bluetooth.le.AdvertisingSetCallback
import android.bluetooth.le.AdvertisingSetParameters
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.ParcelUuid
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Service de fond AegisLock — **émetteur du beacon de présence** (Phase 3).
 *
 * Contrairement à l'ancienne implémentation (qui scannait le PC pour décider du
 * verrouillage), l'auto-lock par distance est désormais décidé **côté desktop**.
 * Le PC n'émet aucun beacon continu (son serveur GATT 0fe8 cesse d'annoncer dès
 * qu'un central se connecte), donc le téléphone ne peut pas le scanner de façon
 * fiable. À la place, ce service **émet en continu un beacon chiffré** que le
 * desktop (déjà en scan) mesure pour décider du verrouillage.
 *
 * Voir DESKTOP_INTERACTIONS.md §Phase 3.
 *
 * Tourne sans Flutter engine : aucune dépendance vers du code Dart.
 */
class LockForegroundService : Service() {

    companion object {
        private const val TAG        = "AegisLockBg"
        private const val CHANNEL_ID = "aegislock_bg"
        private const val NOTIF_ID   = 1001

        const val ACTION_START      = "com.example.aegislock.START_BG"
        const val ACTION_STOP       = "com.example.aegislock.STOP_BG"
        const val ACTION_LOCK_NOW   = "com.example.aegislock.LOCK_NOW"
        const val ACTION_UNLOCK_NOW = "com.example.aegislock.UNLOCK_NOW"

        const val EXTRA_TARGET        = "target_device_id"
        const val EXTRA_IDENTIFIER    = "pairing_identifier"
        const val EXTRA_THRESHOLD     = "threshold"
        const val EXTRA_DELAY         = "delay_sec"
        const val EXTRA_AUTO_UNLOCK   = "auto_unlock_enabled"
        const val EXTRA_CLEAR_PSK     = "clear_psk"

        const val BG_PREFS    = "aegislock_bg"
        const val KEY_ENABLED = "bg_service_enabled"

        private val AEGIS_UUID = UUID.fromString("bf27730d-860a-4e09-889c-2d8b6a9e0fe7")

        // Rafraîchissement du beacon : nouveau counter à chaque battement pour que le
        // desktop l'accepte (anti-replay) et rafraîchisse last_seen + RSSI.
        private const val BEACON_INTERVAL_MS = 2_000L

        // Désarme l'auto-lock côté PC (auto-lock désactivé sur le téléphone).
        private const val BEACON_OFF = "ping|off"

        // Watchdog : relance le beacon toutes les 4 min (anti mort silencieuse de la radio).
        private const val WATCHDOG_INTERVAL_MS = 4 * 60 * 1000L

        // Auto-unlock (déclenché au déverrouillage du téléphone) : debounce 30 s.
        private const val AUTO_UNLOCK_DEBOUNCE_MS = 30_000L

        @Volatile private var _instance: LockForegroundService? = null

        /** Met en pause l'émission du beacon pour libérer la radio pour un GATT/one-shot. */
        fun pauseScanForGatt() { _instance?.pauseBeacon() }

        /** Reprend l'émission du beacon après un GATT/one-shot. */
        fun resumeScanAfterGatt(delayMs: Long = 600) {
            val inst = _instance ?: return
            inst.mainHandler.postDelayed(inst.beaconResumeRunnable, delayMs)
        }

        /** Annule toute reprise de beacon en attente (avant de lancer un nouveau GATT). */
        fun cancelPendingScanRestart() {
            val inst = _instance ?: return
            inst.mainHandler.removeCallbacks(inst.beaconResumeRunnable)
        }
    }

    // ── Settings ──────────────────────────────────────────────────────
    private var targetAddress: String?     = null
    private var pairingIdentifier: String? = null
    private var threshold: Int             = -70
    private var delaySec: Int              = 10
    private var autoUnlockEnabled: Boolean = false

    // ── State ─────────────────────────────────────────────────────────
    // beaconWanted : le beacon DOIT tourner (service démarré normalement). Survit aux
    // pauses temporaires (GATT, commande one-shot) — utilisé par resumeBeacon().
    @Volatile private var beaconWanted = false
    private val beaconRunning  = AtomicBoolean(false)
    private val beaconBuilding = AtomicBoolean(false)

    // Last time auto-unlock was sent (debounce).
    private val lastAutoUnlockSentMs = AtomicLong(0L)

    private val executor    = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    // Callbacks one-shot (commande lock/unlock manuelle/widget) — séparés du beacon.
    private var advertiseCallback: AdvertiseCallback? = null
    private var advertiseSetCallback: Any? = null  // AdvertisingSetCallback (API26+)
    // Callbacks du beacon continu.
    private var beaconSet: Any? = null             // AdvertisingSet (API26+) — handle de mise à jour
    private var beaconSetCallback: Any? = null     // AdvertisingSetCallback (API26+)
    private var beaconLegacyCallback: AdvertiseCallback? = null

    private var wakeLock: PowerManager.WakeLock? = null

    // ── Runnables ─────────────────────────────────────────────────────
    private val beaconResumeRunnable = Runnable { resumeBeacon() }

    private val beaconRefreshRunnable = object : Runnable {
        override fun run() {
            refreshBeacon()
            if (beaconRunning.get()) mainHandler.postDelayed(this, BEACON_INTERVAL_MS)
        }
    }

    private val watchdogRunnable = object : Runnable {
        override fun run() {
            Log.d(TAG, "Watchdog: relance du beacon")
            if (beaconWanted) {
                pauseBeacon()
                mainHandler.postDelayed({ if (beaconWanted) startBeacon() }, 300)
            }
            mainHandler.postDelayed(this, WATCHDOG_INTERVAL_MS)
        }
    }

    // ── Screen + user-present receiver ────────────────────────────────
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    Log.d(TAG, "Screen OFF — acquiring wake lock")
                    acquireWakeLock()
                }
                Intent.ACTION_SCREEN_ON -> {
                    Log.d(TAG, "Screen ON — releasing wake lock")
                    releaseWakeLock()
                }
                Intent.ACTION_USER_PRESENT -> {
                    // Déclenché quand l'utilisateur déverrouille le téléphone (empreinte / PIN).
                    if (!autoUnlockEnabled) return
                    val now      = SystemClock.elapsedRealtime()
                    val lastSent = lastAutoUnlockSentMs.get()
                    if (now - lastSent < AUTO_UNLOCK_DEBOUNCE_MS) {
                        Log.d(TAG, "Phone-unlock debounced")
                        return
                    }
                    lastAutoUnlockSentMs.set(now)
                    Log.d(TAG, "Phone unlocked — sending unlock to PC")
                    sendCommand("unlock")
                }
            }
        }
    }

    // ── Service lifecycle ─────────────────────────────────────────────

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        _instance = this
        createNotificationChannel()
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        registerReceiver(screenReceiver, filter)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                Log.d(TAG, "Stop requested")
                getSharedPreferences(BG_PREFS, Context.MODE_PRIVATE).edit()
                    .putBoolean(KEY_ENABLED, false).apply()
                beaconWanted = false
                stopBeacon()
                loadTargetIfMissing()
                val clearPsk = intent?.getBooleanExtra(EXTRA_CLEAR_PSK, false) == true
                // stopSelf(startId) : sans effet si l'auto-lock est réactivé entre-temps.
                val finish: () -> Unit = {
                    if (clearPsk) PskStore.clear(applicationContext)
                    stopSelf(startId)
                }
                if (targetAddress.isNullOrBlank() || pairingIdentifier.isNullOrBlank()) {
                    finish()
                } else {
                    // Prévient le PC que l'auto-lock est désactivé (sinon l'arrêt des
                    // balises ressemblerait à un départ → verrouillage). Cf. §Phase 3.
                    // Arrêt (et effacement éventuel de la psk) seulement une fois
                    // l'annonce terminée ou en échec — pas sur un délai fixe.
                    sendCommand("ping", payload = BEACON_OFF, onFinished = finish)
                }
                return START_NOT_STICKY
            }
            ACTION_LOCK_NOW -> {
                Log.d(TAG, "Widget lock_now triggered")
                loadTargetIfMissing()
                sendCommand("lock")
                return START_NOT_STICKY
            }
            ACTION_UNLOCK_NOW -> {
                Log.d(TAG, "Widget unlock_now triggered")
                loadTargetIfMissing()
                sendCommand("unlock")
                return START_NOT_STICKY
            }
        }

        val bgPrefs = getSharedPreferences(BG_PREFS, Context.MODE_PRIVATE)
        targetAddress     = intent?.getStringExtra(EXTRA_TARGET)      ?: bgPrefs.getString(EXTRA_TARGET, null)
        pairingIdentifier = intent?.getStringExtra(EXTRA_IDENTIFIER)  ?: bgPrefs.getString(EXTRA_IDENTIFIER, null)
        threshold         = intent?.getIntExtra(EXTRA_THRESHOLD, -70) ?: bgPrefs.getInt(EXTRA_THRESHOLD, -70)
        delaySec          = intent?.getIntExtra(EXTRA_DELAY, 10)      ?: bgPrefs.getInt(EXTRA_DELAY, 10)
        autoUnlockEnabled = intent?.getBooleanExtra(EXTRA_AUTO_UNLOCK, false)
                            ?: bgPrefs.getBoolean(EXTRA_AUTO_UNLOCK, false)

        bgPrefs.edit()
            .putString (EXTRA_TARGET,      targetAddress)
            .putString (EXTRA_IDENTIFIER,  pairingIdentifier)
            .putInt    (EXTRA_THRESHOLD,   threshold)
            .putInt    (EXTRA_DELAY,       delaySec)
            .putBoolean(EXTRA_AUTO_UNLOCK, autoUnlockEnabled)
            .putBoolean(KEY_ENABLED,       true)
            .apply()

        Log.d(TAG, "onStartCommand target=$targetAddress id=$pairingIdentifier " +
                   "threshold=$threshold delay=${delaySec}s autoUnlock=$autoUnlockEnabled")

        // Fresh service lifecycle → drop any stale cached ECIES key so the first beacon
        // re-runs Phase 1 (covers a PC-side app restart that invalidated its session key).
        EciesBleClient.invalidateSession()

        startForeground(NOTIF_ID, buildNotification("Émission du beacon de présence"))

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (!pm.isInteractive) {
            Log.d(TAG, "Screen already off at start — acquiring wake lock immediately")
            acquireWakeLock()
        }

        beaconWanted = true
        startBeacon()

        mainHandler.removeCallbacks(watchdogRunnable)
        mainHandler.postDelayed(watchdogRunnable, WATCHDOG_INTERVAL_MS)

        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // stopWithTask=false keeps the service alive after the app is swiped away from recents.
        Log.d(TAG, "onTaskRemoved — service continues in background")
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        Log.d(TAG, "onDestroy")
        _instance = null
        beaconWanted = false
        mainHandler.removeCallbacks(watchdogRunnable)
        stopBeacon()
        unregisterReceiver(screenReceiver)
        releaseWakeLock()
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun loadTargetIfMissing() {
        if (!targetAddress.isNullOrBlank()) return
        val bgPrefs = getSharedPreferences(BG_PREFS, Context.MODE_PRIVATE)
        targetAddress     = bgPrefs.getString(EXTRA_TARGET, null)
        pairingIdentifier = bgPrefs.getString(EXTRA_IDENTIFIER, null)
    }

    // ── Beacon de présence (Phase 3) ──────────────────────────────────

    private fun bleAdvertiser(): BluetoothLeAdvertiser? =
        (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
            ?.adapter?.bluetoothLeAdvertiser

    private fun startBeacon() {
        if (targetAddress.isNullOrBlank() || pairingIdentifier.isNullOrBlank()) {
            Log.w(TAG, "startBeacon: cible/identifiant manquant")
            return
        }
        if (EciesBleClient.gattActive.get()) {
            Log.d(TAG, "startBeacon: GATT en cours — différé")
            return
        }
        if (!beaconRunning.compareAndSet(false, true)) return
        mainHandler.removeCallbacks(beaconRefreshRunnable)
        mainHandler.post(beaconRefreshRunnable)
        Log.d(TAG, "Beacon de présence démarré")
    }

    private fun stopBeacon() {
        beaconRunning.set(false)
        mainHandler.removeCallbacks(beaconRefreshRunnable)
        mainHandler.removeCallbacks(beaconResumeRunnable)
        stopBeaconAdvertising()
    }

    /** Pause temporaire (GATT/one-shot). beaconWanted reste vrai → resumeBeacon() relancera. */
    private fun pauseBeacon() {
        mainHandler.removeCallbacks(beaconRefreshRunnable)
        beaconRunning.set(false)
        stopBeaconAdvertising()
    }

    private fun resumeBeacon() {
        if (!beaconWanted) return
        startBeacon()
    }

    private fun refreshBeacon() {
        if (!beaconRunning.get()) return
        if (EciesBleClient.gattActive.get()) return  // ne pas émettre pendant un GATT
        if (!beaconBuilding.compareAndSet(false, true)) return
        val addr = targetAddress
        val id   = pairingIdentifier
        if (addr.isNullOrBlank() || id.isNullOrBlank()) { beaconBuilding.set(false); return }
        executor.execute {
            try {
                // Seuil + délai voyagent dans le beacon (cf. DESKTOP_INTERACTIONS.md §Phase 3).
                val payload = "ping|$threshold|$delaySec"
                val mfr = EciesBleClient(applicationContext)
                    .buildEncryptedManufacturerData(
                        deviceAddress = addr,
                        identifier    = id,
                        command       = "",
                        payload       = payload,
                    )
                mainHandler.post { advertiseBeacon(mfr) }
            } catch (e: Exception) {
                Log.e(TAG, "refreshBeacon build failed: $e")
            } finally {
                beaconBuilding.set(false)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun advertiseBeacon(mfr: ByteArray) {
        if (!beaconRunning.get()) return
        val advertiser = bleAdvertiser() ?: run {
            Log.e(TAG, "advertiseBeacon: aucun LE advertiser")
            return
        }
        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(AEGIS_UUID))
            .addManufacturerData(0xFFFF, mfr)
            .setIncludeDeviceName(false)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val existing = beaconSet as? AdvertisingSet
            if (existing != null) {
                try { existing.setAdvertisingData(data); return }
                catch (e: Exception) { Log.w(TAG, "setAdvertisingData: $e"); beaconSet = null }
            }
            startBeaconSet(advertiser, data)
        } else {
            startBeaconLegacy(advertiser, data)
        }
    }

    @SuppressLint("MissingPermission")
    private fun startBeaconSet(advertiser: BluetoothLeAdvertiser, data: AdvertiseData) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val params = AdvertisingSetParameters.Builder()
            .setLegacyMode(false)
            .setInterval(AdvertisingSetParameters.INTERVAL_MEDIUM)
            .setTxPowerLevel(AdvertisingSetParameters.TX_POWER_MEDIUM)
            .setConnectable(false)
            .build()

        val cb = object : AdvertisingSetCallback() {
            override fun onAdvertisingSetStarted(set: AdvertisingSet?, txPower: Int, status: Int) {
                if (status == AdvertisingSetCallback.ADVERTISE_SUCCESS) {
                    beaconSet = set
                    Log.d(TAG, "Beacon advertising started (extended, txPower=$txPower)")
                } else {
                    Log.e(TAG, "Beacon advertising failed status=$status")
                    beaconSet = null
                }
            }
            override fun onAdvertisingSetStopped(set: AdvertisingSet?) {
                Log.d(TAG, "Beacon advertising set stopped")
                beaconSet = null
            }
        }
        beaconSetCallback = cb
        try {
            // duration 0 + maxEvents 0 = émission continue (rafraîchie via setAdvertisingData).
            advertiser.startAdvertisingSet(params, data, null, null, null, 0, 0, cb)
        } catch (e: SecurityException) {
            Log.e(TAG, "startAdvertisingSet (beacon) denied: ${e.message}")
            beaconSetCallback = null
            updateNotification("Permission Bluetooth manquante")
        }
    }

    @SuppressLint("MissingPermission")
    private fun startBeaconLegacy(advertiser: BluetoothLeAdvertiser, data: AdvertiseData) {
        beaconLegacyCallback?.let { try { advertiser.stopAdvertising(it) } catch (_: Exception) {} }
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(false)
            .setTimeout(0)
            .build()
        val cb = object : AdvertiseCallback() {
            override fun onStartFailure(errorCode: Int) {
                Log.e(TAG, "Beacon legacy advertising failed errorCode=$errorCode")
            }
        }
        beaconLegacyCallback = cb
        try {
            advertiser.startAdvertising(settings, data, cb)
        } catch (e: SecurityException) {
            Log.e(TAG, "startAdvertising (beacon legacy) denied: ${e.message}")
            beaconLegacyCallback = null
            updateNotification("Permission Bluetooth manquante")
        }
    }

    @SuppressLint("MissingPermission")
    private fun stopBeaconAdvertising() {
        val advertiser = bleAdvertiser() ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            (beaconSetCallback as? AdvertisingSetCallback)?.let {
                try { advertiser.stopAdvertisingSet(it) } catch (e: Exception) { Log.w(TAG, "stopAdvertisingSet (beacon): $e") }
            }
            beaconSet = null
            beaconSetCallback = null
        } else {
            beaconLegacyCallback?.let {
                try { advertiser.stopAdvertising(it) } catch (e: Exception) { Log.w(TAG, "stopAdvertising (beacon): $e") }
            }
            beaconLegacyCallback = null
        }
    }

    // ── Commande one-shot (widget LOCK_NOW/UNLOCK_NOW, auto-unlock USER_PRESENT) ──

    private fun sendCommand(command: String, payload: String? = null, onFinished: (() -> Unit)? = null) {
        val addr = targetAddress
        val id   = pairingIdentifier
        if (addr.isNullOrBlank() || id.isNullOrBlank()) {
            Log.w(TAG, "sendCommand($command): missing target or identifier")
            onFinished?.let { f -> mainHandler.post { f() } }
            return
        }

        updateNotification(when (command) {
            "lock"   -> "Envoi du verrou au PC…"
            "unlock" -> "Déverrouillage en cours…"
            else     -> "Arrêt du verrouillage automatique…"
        })

        // Pause du beacon continu le temps d'émettre la commande (mono-radio).
        cancelPendingScanRestart()
        mainHandler.post { pauseBeacon() }

        executor.execute {
            Thread.sleep(100) // laisse le beacon s'arrêter avant le GATT/advertise
            try {
                Log.d(TAG, "Building encrypted payload for '$command'")
                val mfrData = EciesBleClient(applicationContext)
                    .buildEncryptedManufacturerData(
                        deviceAddress = addr,
                        identifier    = id,
                        command       = command,
                        payload       = payload,
                    )
                Log.d(TAG, "Payload ready (${mfrData.size} B) — advertising")
                mainHandler.post { advertise(mfrData, command) }
                // Fenêtre d'annonce one-shot : 2 s (+300 ms de relance éventuelle).
                onFinished?.let { f -> mainHandler.postDelayed({ f() }, 2_600) }
            } catch (e: Exception) {
                onFinished?.let { f -> mainHandler.post { f() } }
                Log.e(TAG, "sendCommand ECIES failed: $e")
                updateNotification("Échec — réessai au prochain signal")
            } finally {
                // Reprise du beacon après la fenêtre d'advertising one-shot (~2 s).
                mainHandler.postDelayed(beaconResumeRunnable, 2_400)
            }
        }
    }

    private fun doneText(command: String) = when (command) {
        "lock"   -> "Verrou envoyé"
        "unlock" -> "PC déverrouillé"
        else     -> "Verrouillage automatique désactivé"
    }

    @SuppressLint("MissingPermission")
    private fun advertise(mfrData: ByteArray, command: String) {
        val advertiser = bleAdvertiser()
        if (advertiser == null) {
            Log.e(TAG, "No LE advertiser")
            return
        }

        // Stop any lingering one-shot advertisement before starting a new one.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val prevSetCb = advertiseSetCallback as? AdvertisingSetCallback
            if (prevSetCb != null) {
                try { advertiser.stopAdvertisingSet(prevSetCb) } catch (e: Exception) {
                    Log.w(TAG, "stopAdvertisingSet (prev): $e")
                }
                advertiseSetCallback = null
                mainHandler.postDelayed({ startAdvertiseImpl(advertiser, mfrData, command) }, 300)
                return
            }
        }
        val prevCb = advertiseCallback
        if (prevCb != null) {
            try { advertiser.stopAdvertising(prevCb) } catch (e: Exception) {
                Log.w(TAG, "stopAdvertising (prev): $e")
            }
            advertiseCallback = null
            mainHandler.postDelayed({ startAdvertiseImpl(advertiser, mfrData, command) }, 300)
            return
        }

        startAdvertiseImpl(advertiser, mfrData, command)
    }

    @SuppressLint("MissingPermission")
    private fun startAdvertiseImpl(advertiser: BluetoothLeAdvertiser,
                                   mfrData: ByteArray, command: String) {
        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(AEGIS_UUID))
            .addManufacturerData(0xFFFF, mfrData)
            .setIncludeDeviceName(false)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startAdvertiseExtended(advertiser, data, command)
        } else {
            startAdvertiseLegacy(advertiser, data, command)
        }
    }

    @SuppressLint("MissingPermission")
    private fun startAdvertiseExtended(advertiser: BluetoothLeAdvertiser,
                                       data: AdvertiseData, command: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val params = AdvertisingSetParameters.Builder()
            .setLegacyMode(false)
            .setInterval(AdvertisingSetParameters.INTERVAL_LOW)
            .setTxPowerLevel(AdvertisingSetParameters.TX_POWER_HIGH)
            .setConnectable(false)
            .build()

        val cb = object : AdvertisingSetCallback() {
            override fun onAdvertisingSetStarted(set: AdvertisingSet?, txPower: Int, status: Int) {
                if (status == AdvertisingSetCallback.ADVERTISE_SUCCESS) {
                    Log.d(TAG, "'$command' advertisement started (extended, txPower=$txPower)")
                    updateNotification(doneText(command))
                } else {
                    Log.e(TAG, "Extended advertising failed status=$status")
                    advertiseSetCallback = null
                    updateNotification("Échec publicité BLE ($status)")
                }
            }
            override fun onAdvertisingSetStopped(set: AdvertisingSet?) {
                Log.d(TAG, "'$command' advertising set stopped")
                advertiseSetCallback = null
                updateNotification("Émission du beacon de présence")
            }
        }
        advertiseSetCallback = cb
        // duration in units of 10ms; 200 = 2000ms auto-stop
        try {
            advertiser.startAdvertisingSet(params, data, null, null, null, 0, 200, cb)
        } catch (e: SecurityException) {
            Log.e(TAG, "startAdvertisingSet denied: ${e.message}")
            advertiseSetCallback = null
            updateNotification("Permission Bluetooth manquante")
        }
    }

    @SuppressLint("MissingPermission")
    private fun startAdvertiseLegacy(advertiser: BluetoothLeAdvertiser,
                                     data: AdvertiseData, command: String) {
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .setConnectable(false)
            .setTimeout(2_000)
            .build()

        advertiseCallback = object : AdvertiseCallback() {
            override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
                Log.d(TAG, "'$command' advertisement started (legacy)")
                updateNotification(doneText(command))
                mainHandler.postDelayed({
                    updateNotification("Émission du beacon de présence")
                }, 2_500)
            }
            override fun onStartFailure(errorCode: Int) {
                Log.e(TAG, "Legacy advertisement failed errorCode=$errorCode")
                updateNotification("Échec publicité BLE ($errorCode)")
            }
        }
        try {
            advertiser.startAdvertising(settings, data, advertiseCallback)
        } catch (e: SecurityException) {
            Log.e(TAG, "startAdvertising denied: ${e.message}")
            advertiseCallback = null
            updateNotification("Permission Bluetooth manquante")
        }
    }

    // ── Wake lock ─────────────────────────────────────────────────────

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "AegisLock::BgBeaconWakeLock",
        ).also {
            it.acquire()
            Log.d(TAG, "Wake lock acquired (indefinite)")
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let {
            if (it.isHeld) {
                it.release()
                Log.d(TAG, "Wake lock released")
            }
        }
        wakeLock = null
    }

    // ── Notification ──────────────────────────────────────────────────

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel(
                CHANNEL_ID,
                "AegisLock Surveillance",
                NotificationManager.IMPORTANCE_MIN,
            ).apply {
                description = "Verrouillage automatique BLE"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_SECRET
            }
            getSystemService(NotificationManager::class.java)?.createNotificationChannel(ch)
        }
    }

    private fun buildNotification(status: String): Notification {
        val pi = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).apply { flags = Intent.FLAG_ACTIVITY_SINGLE_TOP },
            PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentTitle("AegisLock — Actif")
            .setContentText(status)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(pi)
            .build()
    }

    private fun updateNotification(status: String) {
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
            .notify(NOTIF_ID, buildNotification(status))
    }
}
