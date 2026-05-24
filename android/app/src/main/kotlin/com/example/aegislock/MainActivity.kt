package com.example.aegislock

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {

	private val executor = Executors.newSingleThreadExecutor()

	override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
		super.configureFlutterEngine(flutterEngine)

		// ── Channel 1: ECIES encryption ───────────────────────────────
		val eciesChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aegislock/ecies")
		val client = EciesBleClient(applicationContext)

		eciesChannel.setMethodCallHandler { call, result ->
			when (call.method) {
				"buildEncryptedManufacturerData" -> {
					val args = call.arguments as? Map<*, *> ?: run {
						result.error("bad_args", "Expected map arguments", null)
						return@setMethodCallHandler
					}

					val deviceAddress = args["deviceAddress"] as? String
					val identifier    = args["identifier"] as? String
					val command       = args["command"] as? String
					val payload       = args["payload"] as? String
					val timeoutMs     = (args["timeoutMs"] as? Number)?.toLong() ?: 12_000L

					if (deviceAddress.isNullOrBlank() || identifier.isNullOrBlank() ||
					    (payload.isNullOrBlank() && command.isNullOrBlank())) {
						result.error("bad_args", "deviceAddress/identifier and (command or payload) required", null)
						return@setMethodCallHandler
					}

					// Stop background BLE scan to free controller resources for GATT.
					LockForegroundService.pauseScanForGatt()

					executor.execute {
						Thread.sleep(100) // wait for scan to fully stop
						try {
							val bytes = client.buildEncryptedManufacturerData(
								deviceAddress = deviceAddress,
								identifier    = identifier,
								command       = command ?: "",
								payload       = payload,
								timeoutMs     = timeoutMs,
							)
							LockForegroundService.resumeScanAfterGatt(600)
							runOnUiThread { result.success(bytes) }
						} catch (t: Throwable) {
							LockForegroundService.resumeScanAfterGatt(600)
							runOnUiThread { result.error("ecies_failed", t.message ?: t.toString(), null) }
						}
					}
				}
				else -> result.notImplemented()
			}
		}

		// ── Channel 2: background lock service ────────────────────────
		val bgChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aegislock/background")

		bgChannel.setMethodCallHandler { call, result ->
			when (call.method) {
				"startAutoLockService" -> {
					val args           = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
					val targetAddress  = args["targetAddress"]  as? String ?: ""
					val identifier     = args["identifier"]     as? String ?: ""
					val threshold      = (args["threshold"] as? Number)?.toInt() ?: -70
					val autoUnlock     = args["autoUnlock"] as? Boolean ?: false

					if (targetAddress.isBlank() || identifier.isBlank()) {
						result.error("bad_args", "targetAddress and identifier required", null)
						return@setMethodCallHandler
					}

					// Persist for START_STICKY restart (no intent extras on restart)
					getSharedPreferences("aegislock_bg", Context.MODE_PRIVATE).edit()
						.putString(LockForegroundService.EXTRA_TARGET,      targetAddress)
						.putString(LockForegroundService.EXTRA_IDENTIFIER,  identifier)
						.putInt   (LockForegroundService.EXTRA_THRESHOLD,   threshold)
						.putBoolean(LockForegroundService.EXTRA_AUTO_UNLOCK, autoUnlock)
						.apply()

					val intent = Intent(this, LockForegroundService::class.java).apply {
						action = LockForegroundService.ACTION_START
						putExtra(LockForegroundService.EXTRA_TARGET,      targetAddress)
						putExtra(LockForegroundService.EXTRA_IDENTIFIER,  identifier)
						putExtra(LockForegroundService.EXTRA_THRESHOLD,   threshold)
						putExtra(LockForegroundService.EXTRA_AUTO_UNLOCK, autoUnlock)
					}

					if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
						startForegroundService(intent)
					} else {
						startService(intent)
					}
					result.success(null)
				}

				"stopAutoLockService" -> {
					val intent = Intent(this, LockForegroundService::class.java).apply {
						action = LockForegroundService.ACTION_STOP
					}
					startService(intent)
					result.success(null)
				}

				"isBatteryOptimizationDisabled" -> {
					val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
					result.success(pm.isIgnoringBatteryOptimizations(packageName))
				}

				"requestDisableBatteryOptimization" -> {
					// Opens system dialog asking the user to exempt this app.
					// Requires REQUEST_IGNORE_BATTERY_OPTIMIZATIONS in manifest.
					val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
						data = Uri.parse("package:$packageName")
					}
					startActivity(intent)
					result.success(null)
				}

				else -> result.notImplemented()
			}
		}
	}
}