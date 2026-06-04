import 'package:permission_handler/permission_handler.dart';

/// Runtime permissions AegisLock needs before touching the BLE radio.
///
/// On Android 12+ (API 31) BLE scan/advertise/connect are runtime permissions.
/// The pairing flow happened to request SCAN/CONNECT, but **ADVERTISE was never
/// requested** — so the first `startAdvertising` threw an uncaught
/// `SecurityException: Need android.permission.BLUETOOTH_ADVERTISE` and the app
/// crashed. This helper requests the whole set up-front so that never happens.
class AegisPermissions {
  /// The BLE permissions without which the app cannot work at all.
  static const List<Permission> _critical = <Permission>[
    Permission.bluetoothScan,
    Permission.bluetoothAdvertise,
    Permission.bluetoothConnect,
  ];

  /// Best-effort extras: notifications (foreground-service banner, API 33+) and
  /// location. `BLUETOOTH_SCAN` is declared `neverForLocation`, so location is
  /// NOT needed for scanning on API 31+; it only matters for BLE scan on API
  /// 24–30. We request it but treat denial as non-blocking.
  static const List<Permission> _optional = <Permission>[
    Permission.notification,
    Permission.locationWhenInUse,
  ];

  /// Request everything once. Already-granted permissions resolve instantly
  /// without a prompt, so this is safe to call on every app start.
  /// Returns `true` when all [_critical] BLE permissions are granted.
  static Future<bool> ensure() async {
    await [..._critical, ..._optional].request();

    for (final permission in _critical) {
      if (!await permission.isGranted) return false;
    }
    return true;
  }
}
