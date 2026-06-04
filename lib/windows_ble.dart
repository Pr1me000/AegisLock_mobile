import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// UUIDs et helpers du **service GATT Windows** d'AegisLock.
///
/// Le PC Windows expose un service GATT distinct du service Linux (`…0fe7`) pour
/// qu'un téléphone parrainé sur les deux OS les distingue à la découverte. Les
/// derniers nibbles `9 / a / b / c` identifient les caractéristiques Windows.
///
/// Gelés dans `docs/crypto/cryptographie-mobile.md` §10.1 et
/// `docs/crypto/chiffrement_windows.md`. Toute dérive d'un octet → rejet PC.
class WindowsBle {
  /// Service GATT Windows (présent uniquement sur un PC Windows AegisLock).
  static const String service = "bf27730d-860a-4e09-889c-2d8b6a9e0fe9";

  /// Enrôlement : le téléphone WRITE sa pubKey ECDSA SEC1 (65 o) après le PIN.
  static const String charEnrollment = "bf27730d-860a-4e09-889c-2d8b6a9e0fea";

  /// Nonce : le PC NOTIFY un nonce 32 o (challenge d'unlock).
  static const String charNonce = "bf27730d-860a-4e09-889c-2d8b6a9e0feb";

  /// Signature : le téléphone WRITE `r‖s` (64 o) ou un write vide (0 o = refus).
  static const String charSignature = "bf27730d-860a-4e09-889c-2d8b6a9e0fec";

  /// Tailles wire (octets) — voir spec.
  static const int pubKeyLen    = 65;
  static const int nonceLen     = 32;
  static const int signatureLen = 64;

  /// Cherche une caractéristique par UUID dans la liste de services découverts.
  /// Retourne `null` si le service ou la caractéristique est absent (ex. PC Linux,
  /// qui n'expose pas le service Windows).
  static BluetoothCharacteristic? findChar(
    List<BluetoothService> services,
    String serviceUuid,
    String charUuid,
  ) {
    final svc = serviceUuid.toLowerCase();
    final chr = charUuid.toLowerCase();
    for (final s in services) {
      if (s.uuid.toString().toLowerCase() != svc) continue;
      for (final c in s.characteristics) {
        if (c.uuid.toString().toLowerCase() == chr) return c;
      }
    }
    return null;
  }

  /// True si la liste de services contient le service GATT Windows.
  static bool hasWindowsService(List<BluetoothService> services) {
    final svc = service.toLowerCase();
    return services.any((s) => s.uuid.toString().toLowerCase() == svc);
  }
}
