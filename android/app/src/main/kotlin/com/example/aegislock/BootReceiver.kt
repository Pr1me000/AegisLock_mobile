package com.example.aegislock

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

/**
 * Restarts LockForegroundService after a device reboot or app update,
 * provided the user had auto-lock enabled when the phone was last running.
 */
class BootReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "AegisBoot"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED) return

        val prefs = context.getSharedPreferences(LockForegroundService.BG_PREFS, Context.MODE_PRIVATE)
        val enabled     = prefs.getBoolean(LockForegroundService.KEY_ENABLED, false)
        val target      = prefs.getString(LockForegroundService.EXTRA_TARGET, null)
        val identifier  = prefs.getString(LockForegroundService.EXTRA_IDENTIFIER, null)
        val threshold   = prefs.getInt(LockForegroundService.EXTRA_THRESHOLD, -70)
        val autoUnlock  = prefs.getBoolean(LockForegroundService.EXTRA_AUTO_UNLOCK, false)

        if (!enabled || target.isNullOrBlank() || identifier.isNullOrBlank()) {
            Log.d(TAG, "Auto-lock not enabled or missing config — skipping restart")
            return
        }

        Log.d(TAG, "Boot/update detected — restarting LockForegroundService")

        val serviceIntent = Intent(context, LockForegroundService::class.java).apply {
            setAction(LockForegroundService.ACTION_START)
            putExtra(LockForegroundService.EXTRA_TARGET,      target)
            putExtra(LockForegroundService.EXTRA_IDENTIFIER,  identifier)
            putExtra(LockForegroundService.EXTRA_THRESHOLD,   threshold)
            putExtra(LockForegroundService.EXTRA_AUTO_UNLOCK, autoUnlock)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            context.startForegroundService(serviceIntent)
        } else {
            context.startService(serviceIntent)
        }
    }
}
