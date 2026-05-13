import 'package:flutter/services.dart';

class SecurityService {
  static const MethodChannel _channel = MethodChannel('aegislock/ecies');

  /// Returns the exact manufacturerData payload to broadcast:
  /// counter(4) || ciphertext || tag(16)
  ///
  /// [identifier] is the device identifier used to derive TOKEN = SHA-256(identifier)
  /// on Android side.
  static Future<Uint8List> buildEncryptedManufacturerData({
    required String deviceAddress,
    required String identifier,
    required String command,
    String? payload,
    int timeoutMs = 12000,
  }) async {
    final Uint8List? bytes = await _channel.invokeMethod<Uint8List>(
      'buildEncryptedManufacturerData',
      <String, Object?>{
        'deviceAddress': deviceAddress,
        'identifier': identifier,
        'command': command,
        if (payload != null) 'payload': payload,
        'timeoutMs': timeoutMs,
      },
    );

    if (bytes == null) {
      throw PlatformException(code: 'null_result', message: 'Android returned null bytes');
    }
    return bytes;
  }
}