import 'dart:math';

/// Conversion RSSI (dBm) → distance estimée (mètres).
///
/// Modèles issus de : Dobrilovic et al., "Tools for modelling distance
/// estimation based on RSSI", CEUR-WS Vol-2638, paper4 (2020).
///
/// Modèle par défaut : exponentiel — RMSE 3.13 m sur le dataset du papier.
class RssiDistance {
  static const double _r0 = -62.37; // RSSI à 1 m (formule free-space)
  static const double _n  = 2.5;    // exposant path-loss fitté

  /// Modèle exponentiel — meilleur RMSE du papier (3.13 m).
  static double fromRssi(int rssi) =>
      0.0627 * exp(-0.06 * rssi.toDouble());

  /// Inverse du modèle exponentiel : distance (m) → seuil RSSI (dBm).
  /// Permet de configurer l'auto-verrou en mètres tout en gardant un seuil
  /// RSSI côté service natif (le contrat avec le desktop reste inchangé).
  static int rssiForDistance(double meters) {
    final m = meters.clamp(0.3, 60.0);
    return (-log(m / 0.0627) / 0.06).round();
  }

  /// Modèle path-loss (log-distance).
  static double pathLoss(int rssi) =>
      pow(10.0, (_r0 - rssi) / (10.0 * _n)).toDouble();

  /// Formate la distance en chaîne lisible (arrondie à 0.1 m).
  static String format(int rssi) {
    final d = fromRssi(rssi);
    if (d < 1.0) return '<1 m';
    if (d > 50.0) return '>50 m';
    return '~${d.toStringAsFixed(1)} m';
  }
}
