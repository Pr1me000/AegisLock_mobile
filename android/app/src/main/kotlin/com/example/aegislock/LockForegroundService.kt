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
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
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
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

class LockForegroundService : Service() {

    companion object {
        private const val TAG        = "AegisLockBg"
        private const val CHANNEL_ID = "aegislock_bg"
        private const val NOTIF_ID   = 1001

        const val ACTION_START    = "com.example.aegislock.START_BG"
        const val ACTION_STOP     = "com.example.aegislock.STOP_BG"
        const val ACTION_LOCK_NOW = "com.example.aegislock.LOCK_NOW"

        const val EXTRA_TARGET        = "target_device_id"
        const val EXTRA_IDENTIFIER    = "pairing_identifier"
        const val EXTRA_THRESHOLD     = "threshold"
        const val EXTRA_AUTO_UNLOCK   = "auto_unlock_enabled"

        const val BG_PREFS    = "aegislock_bg"
        const val KEY_ENABLED = "bg_service_enabled"

        private val AEGIS_UUID = UUID.fromString("bf27730d-860a-4e09-889c-2d8b6a9e0fe7")

        // If target device hasn't appeared for this long → assume out of range.
        private const val ABSENCE_TIMEOUT_MS = 8_000L

        // How often to poll for device absence (independent of watchdog scan restart).
        private const val ABSENCE_CHECK_INTERVAL_MS = 3_000L

        // Watchdog: restart BLE scan every 4 minutes to prevent silent scan death.
        private const val WATCHDOG_INTERVAL_MS = 4 * 60 * 1000L

        // Auto-unlock: must be within this RSSI to trigger (≈1 m).
        private const val AUTO_UNLOCK_RSSI_THRESHOLD = -50

        // Minimum interval between auto-unlock sends (30 s debounce).
        private const val AUTO_UNLOCK_DEBOUNCE_MS = 30_000L

        // Shared instance for in-process scan pause/resume (used by MainActivity ECIES handler).
        @Volatile private var _instance: LockForegroundService? = null

        /** Stop the background BLE scan to free controller resources for a GATT connection. */
        fun pauseScanForGatt() { _instance?.stopBleScan() }

        /** Restart the background BLE scan after a GATT connection is done. */
        fun resumeScanAfterGatt(delayMs: Long = 600) {
            _instance?.mainHandler?.postDelayed({ _instance?.startBleScan() }, delayMs)
        }
    }

    // ── Settings ──────────────────────────────────────────────────────
    private var targetAddress: String?     = null
    private var pairingIdentifier: String? = null
    private var threshold: Int             = -70
    private var autoUnlockEnabled: Boolean = false

    // ── State ─────────────────────────────────────────────────────────
    private val lockSent      = AtomicBoolean(false)
    private val isLockPending = AtomicBoolean(false)
    private val lastRssi      = AtomicInteger(-100)
    private val isScanRunning = AtomicBoolean(false)

    // Last time the target was seen in range.
    private val lastSeenInRangeMs   = AtomicLong(0L)
    // Last time auto-unlock was sent (debounce).
    private val lastAutoUnlockSentMs = AtomicLong(0L)

    private val executor    = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var advertiseCallback: AdvertiseCallback? = null
    // Holds AdvertisingSetCallback on API 26+; typed Any? to avoid compile issues on minSdk 24.
    private var advertiseSetCallback: Any? = null
    private var wakeLock: PowerManager.WakeLock? = null

    // ── Absence checker (runs every ABSENCE_CHECK_INTERVAL_MS) ────────
    // The watchdog only restarts the scan every 4 min; this gives fast lock-on-absence.
    private val absenceCheckRunnable = object : Runnable {
        override fun run() {
            checkAbsence()
            mainHandler.postDelayed(this, ABSENCE_CHECK_INTERVAL_MS)
        }
    }

    // ── Watchdog ──────────────────────────────────────────────────────
    private val watchdogRunnable = object : Runnable {
        override fun run() {
            Log.d(TAG, "Watchdog: restarting BLE scan")
            stopBleScan()
            mainHandler.postDelayed({ startBleScan() }, 300)
            mainHandler.postDelayed(this, WATCHDOG_INTERVAL_MS)
        }
    }

    private fun checkAbsence() {
        val last = lastSeenInRangeMs.get()
        if (last == 0L) return
        val elapsed = SystemClock.elapsedRealtime() - last
        if (elapsed > ABSENCE_TIMEOUT_MS && !lockSent.get() &&
            isLockPending.compareAndSet(false, true)) {
            lockSent.set(true)
            Log.d(TAG, "Absence: device not seen for ${elapsed}ms — sending lock")
            sendCommand("lock")
        }
    }

    // ── Screen + user-present receiver ────────────────────────────────
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    Log.d(TAG, "Screen OFF — acquiring wake lock + restarting scan")
                    acquireWakeLock()
                    stopBleScan()
                    mainHandler.postDelayed({ startBleScan() }, 600)
                }
                Intent.ACTION_SCREEN_ON -> {
                    Log.d(TAG, "Screen ON — releasing wake lock")
                    releaseWakeLock()
                    stopBleScan()
                    mainHandler.postDelayed({ startBleScan() }, 400)
                }
                Intent.ACTION_USER_PRESENT -> {
                    // Fired when the user dismisses the lock screen (fingerprint / PIN).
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

    // ── BLE scan ──────────────────────────────────────────────────────
    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            if (result.device?.address != targetAddress) return
            handleRssi(result.rssi)
        }
        override fun onBatchScanResults(results: MutableList<ScanResult>) {
            results.lastOrNull { it.device?.address == targetAddress }
                   ?.let { handleRssi(it.rssi) }
        }
        override fun onScanFailed(errorCode: Int) {
            isScanRunning.set(false) // release the flag so the retry can start
            // errorCode 2 = FEATURE_UNSUPPORTED, 6 = APPLICATION_REGISTRATION_FAILED (scan rate limit).
            // Rate-limit resets after 30 s; retrying in 5 s just fails again immediately.
            val delayMs = when (errorCode) {
                2, 6 -> 30_000L
                else -> 5_000L
            }
            Log.e(TAG, "BLE scan failed errorCode=$errorCode — retrying in ${delayMs / 1000}s")
            mainHandler.postDelayed({ startBleScan() }, delayMs)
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
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_LOCK_NOW -> {
                Log.d(TAG, "Widget lock_now triggered")
                // Reload credentials from prefs in case service was restarted.
                val bgPrefs = getSharedPreferences(BG_PREFS, Context.MODE_PRIVATE)
                if (targetAddress.isNullOrBlank()) {
                    targetAddress     = bgPrefs.getString(EXTRA_TARGET, null)
                    pairingIdentifier = bgPrefs.getString(EXTRA_IDENTIFIER, null)
                }
                sendCommand("lock")
                return START_NOT_STICKY
            }
        }

        val bgPrefs = getSharedPreferences(BG_PREFS, Context.MODE_PRIVATE)
        targetAddress     = intent?.getStringExtra(EXTRA_TARGET)      ?: bgPrefs.getString(EXTRA_TARGET, null)
        pairingIdentifier = intent?.getStringExtra(EXTRA_IDENTIFIER)  ?: bgPrefs.getString(EXTRA_IDENTIFIER, null)
        threshold         = intent?.getIntExtra(EXTRA_THRESHOLD, -70) ?: bgPrefs.getInt(EXTRA_THRESHOLD, -70)
        autoUnlockEnabled = intent?.getBooleanExtra(EXTRA_AUTO_UNLOCK, false)
                            ?: bgPrefs.getBoolean(EXTRA_AUTO_UNLOCK, false)

        bgPrefs.edit()
            .putString (EXTRA_TARGET,      targetAddress)
            .putString (EXTRA_IDENTIFIER,  pairingIdentifier)
            .putInt    (EXTRA_THRESHOLD,   threshold)
            .putBoolean(EXTRA_AUTO_UNLOCK, autoUnlockEnabled)
            .putBoolean(KEY_ENABLED,       true)
            .apply()

        Log.d(TAG, "onStartCommand target=$targetAddress id=$pairingIdentifier " +
                   "threshold=$threshold autoUnlock=$autoUnlockEnabled")

        lockSent.set(false)
        isLockPending.set(false)
        lastSeenInRangeMs.set(SystemClock.elapsedRealtime())

        startForeground(NOTIF_ID, buildNotification("Surveillance BLE active"))

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (!pm.isInteractive) {
            Log.d(TAG, "Screen already off at start — acquiring wake lock immediately")
            acquireWakeLock()
        }

        startBleScan()

        mainHandler.removeCallbacks(watchdogRunnable)
        mainHandler.postDelayed(watchdogRunnable, WATCHDOG_INTERVAL_MS)

        mainHandler.removeCallbacks(absenceCheckRunnable)
        mainHandler.postDelayed(absenceCheckRunnable, ABSENCE_CHECK_INTERVAL_MS)

        return START_STICKY
    }

    override fun onDestroy() {
        Log.d(TAG, "onDestroy")
        _instance = null
        mainHandler.removeCallbacks(watchdogRunnable)
        mainHandler.removeCallbacks(absenceCheckRunnable)
        unregisterReceiver(screenReceiver)
        releaseWakeLock()
        stopBleScan()
        executor.shutdownNow()
        super.onDestroy()
    }

    // ── RSSI logic ────────────────────────────────────────────────────

    private fun handleRssi(rssi: Int) {
        lastRssi.set(rssi)

        if (rssi >= threshold) {
            lastSeenInRangeMs.set(SystemClock.elapsedRealtime())
            if (lockSent.compareAndSet(true, false)) {
                isLockPending.set(false)
                Log.d(TAG, "Device back in range (rssi=$rssi) — trigger reset")
                updateNotification("Surveillance BLE active")
            }
            return
        }
        if (!lockSent.get() && isLockPending.compareAndSet(false, true)) {
            lockSent.set(true)
            Log.d(TAG, "RSSI=$rssi < threshold=$threshold — scheduling lock")
            sendCommand("lock")
        }
    }

    // ── BLE scan ──────────────────────────────────────────────────────

    @SuppressLint("MissingPermission")
    private fun startBleScan() {
        if (!isScanRunning.compareAndSet(false, true)) {
            Log.d(TAG, "startBleScan: already running — skipped")
            return
        }
        val scanner = (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
            ?.adapter?.bluetoothLeScanner
        if (scanner == null) {
            isScanRunning.set(false)
            Log.e(TAG, "bluetoothLeScanner null — retrying in 10 s")
            mainHandler.postDelayed({ startBleScan() }, 10_000)
            return
        }

        val filter = ScanFilter.Builder()
            .setServiceUuid(ParcelUuid(AEGIS_UUID))
            .build()

        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        val scanMode = if (pm.isInteractive)
            ScanSettings.SCAN_MODE_LOW_LATENCY
        else
            ScanSettings.SCAN_MODE_BALANCED

        val settings = ScanSettings.Builder()
            .setScanMode(scanMode)
            .build()

        scanner.startScan(listOf(filter), settings, scanCallback)
        Log.d(TAG, "BLE scan started (mode=${if (pm.isInteractive) "LOW_LATENCY" else "LOW_POWER"})")
    }

    @SuppressLint("MissingPermission")
    private fun stopBleScan() {
        isScanRunning.set(false)
        try {
            (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
                ?.adapter?.bluetoothLeScanner?.stopScan(scanCallback)
        } catch (e: Exception) {
            Log.w(TAG, "stopScan: $e")
        }
    }

    // ── Command ───────────────────────────────────────────────────────

    private fun sendCommand(command: String) {
        val addr = targetAddress
        val id   = pairingIdentifier
        if (addr.isNullOrBlank() || id.isNullOrBlank()) {
            Log.w(TAG, "sendCommand($command): missing target or identifier")
            if (command == "lock") { isLockPending.set(false); lockSent.set(false) }
            return
        }

        updateNotification(if (command == "lock") "Envoi du verrou au PC…" else "Déverrouillage en cours…")

        // Stop BLE scan to free controller resources for the GATT connection.
        mainHandler.post { stopBleScan() }

        executor.execute {
            Thread.sleep(100) // wait for scan to fully stop before opening GATT
            try {
                Log.d(TAG, "Building encrypted payload for '$command'")
                val mfrData = EciesBleClient(applicationContext)
                    .buildEncryptedManufacturerData(
                        deviceAddress = addr,
                        identifier    = id,
                        command       = command,
                    )
                Log.d(TAG, "Payload ready (${mfrData.size} B) — advertising")
                mainHandler.post { advertise(mfrData, command) }
            } catch (e: Exception) {
                Log.e(TAG, "sendCommand ECIES failed: $e")
                if (command == "lock") {
                    isLockPending.set(false)
                    lockSent.set(false)
                    updateNotification("Échec verrou — réessai au prochain signal")
                }
            } finally {
                // Restart scan ~600 ms after command (give advertiser time to start first).
                mainHandler.postDelayed({ startBleScan() }, 600)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun advertise(mfrData: ByteArray, command: String) {
        val advertiser = (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
            ?.adapter?.bluetoothLeAdvertiser
        if (advertiser == null) {
            Log.e(TAG, "No LE advertiser")
            if (command == "lock") { isLockPending.set(false); lockSent.set(false) }
            return
        }

        // Stop any lingering advertisement before starting a new one.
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
                    updateNotification(if (command == "lock") "Verrou envoyé" else "PC déverrouillé")
                } else {
                    Log.e(TAG, "Extended advertising failed status=$status")
                    advertiseSetCallback = null
                    if (command == "lock") { isLockPending.set(false); lockSent.set(false) }
                    updateNotification("Échec publicité BLE ($status)")
                }
            }
            override fun onAdvertisingSetStopped(set: AdvertisingSet?) {
                Log.d(TAG, "'$command' advertising set stopped")
                advertiseSetCallback = null
                updateNotification("Surveillance BLE active")
                if (command == "lock") isLockPending.set(false)
            }
        }
        advertiseSetCallback = cb
        // duration in units of 10ms; 200 = 2000ms auto-stop
        advertiser.startAdvertisingSet(params, data, null, null, null, 0, 200, cb)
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
                updateNotification(if (command == "lock") "Verrou envoyé" else "PC déverrouillé")
                mainHandler.postDelayed({
                    updateNotification("Surveillance BLE active")
                    if (command == "lock") isLockPending.set(false)
                }, 2_500)
            }
            override fun onStartFailure(errorCode: Int) {
                Log.e(TAG, "Legacy advertisement failed errorCode=$errorCode")
                if (command == "lock") { isLockPending.set(false); lockSent.set(false) }
                updateNotification("Échec publicité BLE ($errorCode)")
            }
        }
        advertiser.startAdvertising(settings, data, advertiseCallback)
    }

    // ── Wake lock ─────────────────────────────────────────────────────

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "AegisLock::BgScanWakeLock",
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
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "Verrouillage automatique BLE"
                setShowBadge(false)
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
