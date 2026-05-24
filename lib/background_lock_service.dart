import 'package:flutter/services.dart';

/// Flutter wrapper for the Android [LockForegroundService].
///
/// The service runs entirely in native Kotlin: it scans BLE, monitors RSSI,
/// and sends an encrypted lock command when the target goes out of range.
/// No Flutter engine is required — it keeps working when the screen is locked.
class BackgroundLockService {
  static const _channel = MethodChannel('aegislock/background');

  /// Start (or update) the background lock service.
  static Future<void> start({
    required String targetAddress,
    required String identifier,
    required int threshold,
    bool autoUnlock = false,
  }) async {
    await _channel.invokeMethod<void>('startAutoLockService', {
      'targetAddress': targetAddress,
      'identifier':    identifier,
      'threshold':     threshold,
      'autoUnlock':    autoUnlock,
    });
  }

  /// Stop the background lock service.
  static Future<void> stop() async {
    await _channel.invokeMethod<void>('stopAutoLockService');
  }

  /// Returns true if Android battery optimization is already disabled for
  /// this app (i.e. the service can run freely in the background).
  static Future<bool> isBatteryOptimizationDisabled() async {
    return await _channel.invokeMethod<bool>('isBatteryOptimizationDisabled') ?? false;
  }

  /// Opens the system dialog asking the user to exempt this app from
  /// battery optimization. Must be called before enabling auto-lock.
  static Future<void> requestDisableBatteryOptimization() async {
    await _channel.invokeMethod<void>('requestDisableBatteryOptimization');
  }
}
