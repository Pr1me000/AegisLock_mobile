import 'package:flutter/services.dart';

/// Flutter wrapper for the Android [LockForegroundService].
///
/// The service runs entirely in native Kotlin: it continuously broadcasts an
/// encrypted presence beacon (carrying the RSSI threshold + grace delay). The
/// desktop measures that beacon's RSSI and locks itself when the phone goes out
/// of range. No Flutter engine is required — it keeps working when the app is
/// killed. See DESKTOP_INTERACTIONS.md §Phase 3.
class BackgroundLockService {
  static const _channel = MethodChannel('aegislock/background');

  /// Start (or update) the presence-beacon service.
  ///
  /// [threshold] is the RSSI (dBm) below which the desktop considers the phone
  /// out of range; [delay] is the grace period (seconds) before it locks.
  static Future<void> start({
    required String targetAddress,
    required String identifier,
    required int threshold,
    int delay = 10,
    bool autoUnlock = false,
  }) async {
    await _channel.invokeMethod<void>('startAutoLockService', {
      'targetAddress': targetAddress,
      'identifier':    identifier,
      'threshold':     threshold,
      'delay':         delay,
      'autoUnlock':    autoUnlock,
    });
  }

  /// Pause the continuous beacon while a one-shot manual command is advertised
  /// (avoids a dual-advertiser conflict on single-radio devices). No-op if the
  /// service is not running.
  static Future<void> pauseBeacon() async {
    try { await _channel.invokeMethod<void>('pauseBeacon'); } catch (_) {}
  }

  /// Resume the continuous beacon after a one-shot manual command.
  static Future<void> resumeBeacon() async {
    try { await _channel.invokeMethod<void>('resumeBeacon'); } catch (_) {}
  }

  /// Stop the background lock service. The service first sends `ping|off` so the
  /// PC disarms its auto-lock. With [clearPsk], the service also forgets the pairing
  /// psk once that last message has been sent (pairing reset).
  static Future<void> stop({bool clearPsk = false}) async {
    await _channel.invokeMethod<void>('stopAutoLockService', {'clearPsk': clearPsk});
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
