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
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class LockForegroundService : Service() {

    companion object {
        private const val TAG        = "AegisLockBg"
        private const val CHANNEL_ID = "aegislock_bg"
        private const val NOTIF_ID   = 1001

        const val ACTION_START = "com.example.aegislock.START_BG"
        const val ACTION_STOP  = "com.example.aegislock.STOP_BG"

        const val EXTRA_TARGET     = "target_device_id"
        const val EXTRA_IDENTIFIER = "pairing_identifier"
        const val EXTRA_THRESHOLD  = "threshold"

        private const val BG_PREFS = "aegislock_bg"
        private val AEGIS_UUID = UUID.fromString("bf27730d-860a-4e09-889c-2d8b6a9e0fe7")
    }

    // ── Settings ──────────────────────────────────────────────────────
    private var targetAddress: String?     = null
    private var pairingIdentifier: String? = null
    private var threshold: Int             = -70

    // ── State (AtomicBoolean — both read from Binder thread in scanCallback) ──
    private val lockSent      = AtomicBoolean(false)
    private val isLockPending = AtomicBoolean(false)

    private val executor    = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    // Kept as field so it isn't GC-collected before onStartSuccess fires
    private var advertiseCallback: AdvertiseCallback? = null

    // PARTIAL_WAKE_LOCK: keeps CPU running while screen is off so BLE scan
    // is not throttled / interrupted by the power management subsystem.
    private var wakeLock: PowerManager.WakeLock? = null

    // ── Screen receiver ───────────────────────────────────────────────
    // On SCREEN_OFF: acquire a PARTIAL_WAKE_LOCK (keeps CPU running) and
    // restart the BLE scan. Without the wake lock, the CPU enters a low-power
    // state that throttles or kills BLE scanning even in a foreground service.
    // On SCREEN_ON: release the wake lock (CPU no longer needs to be forced awake).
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
                    // Refresh scan in case it was degraded while screen was off
                    stopBleScan()
                    mainHandler.postDelayed({ startBleScan() }, 400)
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
            Log.e(TAG, "BLE scan failed errorCode=$errorCode — retrying in 5 s")
            mainHandler.postDelayed({ startBleScan() }, 5_000)
        }
    }

    // ── Service lifecycle ─────────────────────────────────────────────

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        registerReceiver(screenReceiver, filter)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            Log.d(TAG, "Stop requested")
            stopSelf()
            return START_NOT_STICKY
        }

        val bgPrefs = getSharedPreferences(BG_PREFS, Context.MODE_PRIVATE)
        targetAddress     = intent?.getStringExtra(EXTRA_TARGET)     ?: bgPrefs.getString(EXTRA_TARGET, null)
        pairingIdentifier = intent?.getStringExtra(EXTRA_IDENTIFIER) ?: bgPrefs.getString(EXTRA_IDENTIFIER, null)
        threshold         = intent?.getIntExtra(EXTRA_THRESHOLD, -70) ?: bgPrefs.getInt(EXTRA_THRESHOLD, -70)

        // Persist for START_STICKY restart
        bgPrefs.edit()
            .putString(EXTRA_TARGET,     targetAddress)
            .putString(EXTRA_IDENTIFIER, pairingIdentifier)
            .putInt   (EXTRA_THRESHOLD,  threshold)
            .apply()

        Log.d(TAG, "onStartCommand target=$targetAddress id=$pairingIdentifier threshold=$threshold")

        // Reset state each time the service is (re)configured
        lockSent.set(false)
        isLockPending.set(false)

        // startForeground MUST be called quickly (< 5 s on Android 8+)
        startForeground(NOTIF_ID, buildNotification("Surveillance BLE active"))
        startBleScan()

        return START_STICKY
    }

    override fun onDestroy() {
        Log.d(TAG, "onDestroy")
        unregisterReceiver(screenReceiver)
        releaseWakeLock()
        stopBleScan()
        executor.shutdownNow()
        super.onDestroy()
    }

    // ── RSSI logic ────────────────────────────────────────────────────

    private fun handleRssi(rssi: Int) {
        if (rssi >= threshold) {
            if (lockSent.compareAndSet(true, false)) {
                isLockPending.set(false)
                Log.d(TAG, "Device back in range (rssi=$rssi) — trigger reset")
                updateNotification("Surveillance BLE active")
            }
            return
        }
        // Out of range
        if (!lockSent.get() && isLockPending.compareAndSet(false, true)) {
            lockSent.set(true)
            Log.d(TAG, "RSSI=$rssi < threshold=$threshold — scheduling lock")
            sendLock()
        }
    }

    // ── BLE scan ──────────────────────────────────────────────────────

    @SuppressLint("MissingPermission")
    private fun startBleScan() {
        val scanner = (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
            ?.adapter?.bluetoothLeScanner
        if (scanner == null) {
            Log.e(TAG, "bluetoothLeScanner null — retrying in 10 s")
            mainHandler.postDelayed({ startBleScan() }, 10_000)
            return
        }

        val filter = ScanFilter.Builder()
            .setServiceUuid(ParcelUuid(AEGIS_UUID))
            .build()
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()

        scanner.startScan(listOf(filter), settings, scanCallback)
        Log.d(TAG, "BLE scan started")
    }

    @SuppressLint("MissingPermission")
    private fun stopBleScan() {
        try {
            (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
                ?.adapter?.bluetoothLeScanner?.stopScan(scanCallback)
        } catch (e: Exception) {
            Log.w(TAG, "stopScan: $e")
        }
    }

    // ── Lock command ──────────────────────────────────────────────────

    private fun sendLock() {
        val addr = targetAddress
        val id   = pairingIdentifier
        if (addr.isNullOrBlank() || id.isNullOrBlank()) {
            Log.w(TAG, "sendLock: missing target or identifier")
            isLockPending.set(false)
            lockSent.set(false)
            return
        }

        updateNotification("Envoi du verrou au PC…")

        executor.execute {
            try {
                Log.d(TAG, "Building encrypted payload")
                val mfrData = EciesBleClient(applicationContext)
                    .buildEncryptedManufacturerData(
                        deviceAddress = addr,
                        identifier    = id,
                        command       = "lock",
                    )
                Log.d(TAG, "Payload ready (${mfrData.size} B) — advertising")
                mainHandler.post { advertise(mfrData) }
            } catch (e: Exception) {
                Log.e(TAG, "sendLock ECIES failed: $e")
                // Reset so next RSSI drop triggers a retry
                isLockPending.set(false)
                lockSent.set(false)
                updateNotification("Échec verrou — réessai au prochain signal")
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun advertise(mfrData: ByteArray) {
        val advertiser = (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)
            ?.adapter?.bluetoothLeAdvertiser
        if (advertiser == null) {
            Log.e(TAG, "No LE advertiser")
            isLockPending.set(false)
            lockSent.set(false)
            return
        }

        val data = AdvertiseData.Builder()
            .addServiceUuid(ParcelUuid(AEGIS_UUID))
            .addManufacturerData(0xFFFF, mfrData)
            .setIncludeDeviceName(false)
            .build()
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .setConnectable(false)
            .setTimeout(3_000)
            .build()

        advertiseCallback = object : AdvertiseCallback() {
            override fun onStartSuccess(settingsInEffect: AdvertiseSettings?) {
                Log.d(TAG, "Lock advertisement started")
                updateNotification("Verrou envoyé")
                // pending flag released after ad window
                mainHandler.postDelayed({ isLockPending.set(false) }, 4_000)
            }
            override fun onStartFailure(errorCode: Int) {
                Log.e(TAG, "Advertisement failed errorCode=$errorCode")
                isLockPending.set(false)
                lockSent.set(false)   // allow retry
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
            // Max 30 min safety timeout — avoids battery drain if service
            // is left running indefinitely without a SCREEN_ON event.
            it.acquire(30 * 60 * 1000L)
            Log.d(TAG, "Wake lock acquired")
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
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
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
