package com.example.aegislock

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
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

					// Scan pause/resume is handled inside EciesBleClient.performPhase1():
					// only paused when GATT is actually needed (not for cached sessions).
					// This avoids Android's 5-starts/30s scan rate-limit on rapid commands.
					executor.execute {
						try {
							val bytes = client.buildEncryptedManufacturerData(
								deviceAddress = deviceAddress,
								identifier    = identifier,
								command       = command ?: "",
								payload       = payload,
								timeoutMs     = timeoutMs,
							)
							runOnUiThread { result.success(bytes) }
						} catch (t: Throwable) {
							runOnUiThread { result.error("ecies_failed", t.message ?: t.toString(), null) }
						}
					}
				}
				// psk d'appairage (protocole v2) : lue dans le QR, jamais envoyée en BLE.
				"storePsk" -> {
					val text = call.argument<String>("psk")
					if (text.isNullOrBlank()) {
						result.error("bad_args", "psk required", null)
						return@setMethodCallHandler
					}
					executor.execute {
						try {
							val psk = PskStore.fromQrText(text)
							try { PskStore.store(applicationContext, psk) } finally { psk.fill(0) }
							runOnUiThread { result.success(null) }
						} catch (t: Throwable) {
							runOnUiThread { result.error("psk_invalid", t.message ?: t.toString(), null) }
						}
					}
				}
				"validatePsk" -> {
					val text = call.argument<String>("psk") ?: ""
					val ok = try { PskStore.fromQrText(text).fill(0); true } catch (_: Throwable) { false }
					result.success(ok)
				}
				"hasPsk" -> result.success(PskStore.has(applicationContext))
				"clearPsk" -> {
					executor.execute {
						PskStore.clear(applicationContext)
						runOnUiThread { result.success(null) }
					}
				}
				else -> result.notImplemented()
			}
		}

		// ── Channel 1b: Windows ECDSA challenge signing (spec §6) ─────
		// Persistent Keystore key + biometric-gated r||s(64) signature.
		// BLE transport for nonce/signature/enrollment is deferred (UUIDs "à définir").
		val signingChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aegislock/signing")
		val signingClient = WindowsSigningClient(applicationContext)

		signingChannel.setMethodCallHandler { call, result ->
			when (call.method) {
				"isProvisioned" -> {
					executor.execute {
						try {
							val ok = signingClient.isProvisioned()
							runOnUiThread { result.success(ok) }
						} catch (t: Throwable) {
							runOnUiThread { result.error("signing_failed", t.message ?: t.toString(), null) }
						}
					}
				}

				"provision" -> {
					executor.execute {
						try {
							val pub = signingClient.provisionSigningKey() // 65-byte SEC1 pubkey
							runOnUiThread { result.success(pub) }
						} catch (t: Throwable) {
							runOnUiThread { result.error("provision_failed", t.message ?: t.toString(), null) }
						}
					}
				}

				// Enrôlement Windows v2 : pubKey(65) || HMAC(psk, "AegisLock-ENROLL-v1" || pubKey).
				"buildEnrollPayload" -> {
					executor.execute {
						try {
							val pub = signingClient.provisionSigningKey()
							val psk = PskStore.load(applicationContext)
								?: throw IllegalStateException("psk_missing")
							val payload = try {
								EciesBleClient.buildEnrollPayload(psk, pub)
							} finally {
								psk.fill(0)
							}
							runOnUiThread { result.success(payload) }
						} catch (t: Throwable) {
							runOnUiThread { result.error("enroll_failed", t.message ?: t.toString(), null) }
						}
					}
				}

				"exportPublicKey" -> {
					executor.execute {
						try {
							val pub = signingClient.exportPublicKey()
							runOnUiThread { result.success(pub) }
						} catch (t: Throwable) {
							runOnUiThread { result.error("export_failed", t.message ?: t.toString(), null) }
						}
					}
				}

				"signChallenge" -> {
					// Must run on the UI thread: BiometricPrompt requires it.
					val nonce = call.argument<ByteArray>("nonce")
					if (nonce == null || nonce.size != 32) {
						result.error("bad_args", "nonce must be exactly 32 bytes", null)
						return@setMethodCallHandler
					}
					if (!signingClient.isProvisioned()) {
						result.error("not_provisioned", "Signing key not provisioned; call provision first", null)
						return@setMethodCallHandler
					}

					val signature = try {
						signingClient.prepareSignature()
					} catch (t: Throwable) {
						result.error("sign_failed", t.message ?: t.toString(), null)
						return@setMethodCallHandler
					}

					// Guard against double-reply (success then error) across callbacks.
					var replied = false
					val prompt = BiometricPrompt(
						this,
						ContextCompat.getMainExecutor(this),
						object : BiometricPrompt.AuthenticationCallback() {
							override fun onAuthenticationSucceeded(authResult: BiometricPrompt.AuthenticationResult) {
								if (replied) return
								replied = true
								try {
									val sig = authResult.cryptoObject?.signature
										?: throw IllegalStateException("No Signature in CryptoObject")
									val rs = signingClient.completeSignature(sig, nonce) // r||s, 64 bytes
									result.success(rs)
								} catch (t: Throwable) {
									result.error("sign_failed", t.message ?: t.toString(), null)
								}
							}

							override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
								if (replied) return
								replied = true
								result.error("biometric_error", "$errorCode: $errString", null)
							}

							// onAuthenticationFailed: transient (e.g. wrong finger); prompt stays open.
						},
					)

					val info = BiometricPrompt.PromptInfo.Builder()
						.setTitle("Déverrouillage AegisLock")
						.setSubtitle("Validez pour autoriser le déverrouillage")
						.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
						.setNegativeButtonText("Annuler")
						.build()

					prompt.authenticate(info, BiometricPrompt.CryptoObject(signature))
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
					val delay          = (args["delay"] as? Number)?.toInt() ?: 10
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
						.putInt   (LockForegroundService.EXTRA_DELAY,       delay)
						.putBoolean(LockForegroundService.EXTRA_AUTO_UNLOCK, autoUnlock)
						.apply()

					val intent = Intent(this, LockForegroundService::class.java).apply {
						action = LockForegroundService.ACTION_START
						putExtra(LockForegroundService.EXTRA_TARGET,      targetAddress)
						putExtra(LockForegroundService.EXTRA_IDENTIFIER,  identifier)
						putExtra(LockForegroundService.EXTRA_THRESHOLD,   threshold)
						putExtra(LockForegroundService.EXTRA_DELAY,       delay)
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
					val clearPsk = (call.arguments as? Map<*, *>)?.get("clearPsk") as? Boolean ?: false
					val intent = Intent(this, LockForegroundService::class.java).apply {
						action = LockForegroundService.ACTION_STOP
						putExtra(LockForegroundService.EXTRA_CLEAR_PSK, clearPsk)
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

				// Le dashboard met en pause le beacon continu autour d'une commande
				// manuelle (flutter_ble_peripheral) pour éviter un conflit d'advertising
				// sur les appareils mono-radio. No-op si le service ne tourne pas.
				"pauseBeacon" -> {
					LockForegroundService.cancelPendingScanRestart()
					LockForegroundService.pauseScanForGatt()
					result.success(null)
				}
				"resumeBeacon" -> {
					LockForegroundService.resumeScanAfterGatt(400)
					result.success(null)
				}

				else -> result.notImplemented()
			}
		}
	}
}