import 'package:flutter/services.dart';

class SecurityService {
  static const MethodChannel _channel = MethodChannel('aegislock/ecies');

  /// Returns the exact manufacturerData payload to broadcast:
  /// counter(4) || ciphertext || tag(16)
  ///
  /// [identifier] is the PC name (`AegisLock-<host>`), used to find the PC when its
  /// BLE address rotates. Phase 1 is authenticated by the pairing `psk` (see
  /// [storePsk]), never by the identifier.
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

  /// True si [pskText] (base64url du QR) décode en une psk de 32 octets.
  static Future<bool> validatePsk(String pskText) async {
    return await _channel.invokeMethod<bool>('validatePsk', {'psk': pskText}) ?? false;
  }

  /// Range la psk d'appairage (protocole v2) dans le stockage adossé au Keystore.
  /// Invalide la session ECIES en cache.
  static Future<void> storePsk(String pskText) async {
    await _channel.invokeMethod<void>('storePsk', {'psk': pskText});
  }

  /// True si une psk d'appairage est enregistrée (appairage v2).
  static Future<bool> hasPsk() async {
    return await _channel.invokeMethod<bool>('hasPsk') ?? false;
  }

  /// Oublie la psk (réinitialisation de l'appairage).
  static Future<void> clearPsk() async {
    await _channel.invokeMethod<void>('clearPsk');
  }
}

/// Contenu d'un QR d'appairage AegisLock v2 : `AegisLock-<host>:<PIN>:<psk>`.
class PairingQr {
  final String identifier;
  final String pin;
  final String psk;
  const PairingQr(this.identifier, this.pin, this.psk);

  /// Retourne null si le QR n'est pas au format v2 (ancien PC sans psk, ou QR étranger).
  static PairingQr? parse(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length < 3) return null;
    final psk = parts.last.trim();
    final pin = parts[parts.length - 2].trim();
    final identifier = parts.sublist(0, parts.length - 2).join(':').trim();
    if (identifier.isEmpty || pin.isEmpty || psk.isEmpty) return null;
    if (!RegExp(r'^[0-9]+$').hasMatch(pin)) return null;
    return PairingQr(identifier, pin, psk);
  }
}