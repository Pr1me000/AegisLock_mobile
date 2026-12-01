import 'package:flutter/services.dart';

/// Dart facade for the Windows ECDSA challenge-response signing (spec §6).
///
/// The persistent P-256 key lives in the AndroidKeyStore (alias `aegislock_signing`)
/// and never leaves it; every signature is gated by a strong-biometric prompt.
///
/// The BLE transport that carries these byte arrays to the PC is implemented in
/// Dart over `flutter_blue_plus` (UUIDs now frozen — see `WindowsBle`):
/// - enrollment ([provision] → pubKey written on `…0fea`) in `lib/screens/pairing.dart`,
/// - unlock challenge-response ([signChallenge] over the nonce from `…0feb`, result
///   written on `…0fec`) in `lib/windows_unlock_service.dart`.
class WindowsSigningService {
  static const MethodChannel _channel = MethodChannel('aegislock/signing');

  /// Whether the persistent signing key already exists in the Keystore.
  static Future<bool> isProvisioned() async {
    return await _channel.invokeMethod<bool>('isProvisioned') ?? false;
  }

  /// Create the persistent signing key (idempotent) and return the phone's
  /// public key as 65 raw bytes (SEC1 uncompressed `0x04 || X || Y`) — the value
  /// the PC stores as `pubkey.bin` during Windows enrollment.
  static Future<Uint8List> provision() async {
    final Uint8List? pub = await _channel.invokeMethod<Uint8List>('provision');
    if (pub == null) {
      throw PlatformException(code: 'null_result', message: 'provision returned null');
    }
    return pub;
  }

  /// Write d'enrôlement Windows (protocole v2, 97 octets) :
  /// `pubKey(65) || HMAC-SHA256(psk, "AegisLock-ENROLL-v1" || pubKey)`.
  /// Provisionne la clé si besoin. Requiert la psk d'appairage déjà enregistrée.
  static Future<Uint8List> buildEnrollPayload() async {
    final Uint8List? payload = await _channel.invokeMethod<Uint8List>('buildEnrollPayload');
    if (payload == null || payload.length != 97) {
      throw PlatformException(code: 'bad_result', message: 'buildEnrollPayload invalide');
    }
    return payload;
  }

  /// Public key of the existing signing pair (65 raw bytes). Throws if not provisioned.
  static Future<Uint8List> exportPublicKey() async {
    final Uint8List? pub = await _channel.invokeMethod<Uint8List>('exportPublicKey');
    if (pub == null) {
      throw PlatformException(code: 'null_result', message: 'exportPublicKey returned null');
    }
    return pub;
  }

  /// Sign the PC's 32-byte challenge [nonce] after a strong-biometric prompt.
  /// Le message signé est `"AegisLock-UNLOCK-v1" || nonce` (séparation de domaine).
  /// Returns the signature as raw `r || s` (64 bytes), the format expected by the
  /// PC's `BCryptVerifySignature`.
  static Future<Uint8List> signChallenge(Uint8List nonce) async {
    if (nonce.length != 32) {
      throw ArgumentError('nonce must be exactly 32 bytes (got ${nonce.length})');
    }
    final Uint8List? sig = await _channel.invokeMethod<Uint8List>(
      'signChallenge',
      <String, Object?>{'nonce': nonce},
    );
    if (sig == null) {
      throw PlatformException(code: 'null_result', message: 'signChallenge returned null');
    }
    return sig;
  }
}
