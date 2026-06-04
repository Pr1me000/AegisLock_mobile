import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'permissions.dart';
import 'windows_ble.dart';
import 'windows_signing_service.dart';

/// Étapes du challenge-response d'unlock Windows (pour l'UI).
enum WindowsUnlockPhase {
  connecting,    // connexion GATT au PC
  discovering,   // découverte du service Windows
  waitingForPc,  // connecté, en attente du nonce (l'utilisateur clique la tuile sur le PC)
  signing,       // nonce reçu, signature biométrique en cours
  sending,       // envoi de la signature
  success,       // PC déverrouillé (signature acceptée)
  failed,        // échec (message)
}

class WindowsUnlockState {
  final WindowsUnlockPhase phase;
  final String? message;
  const WindowsUnlockState(this.phase, [this.message]);
}

/// Orchestration BLE du déverrouillage Windows par challenge-response ECDSA.
///
/// Séquence (cf. DESKTOP_INTERACTIONS.md §Windows / `chiffrement_windows.md`) :
/// 1. Connecte le PC, découvre le service Windows `…0fe9`.
/// 2. Subscribe au nonce `…0feb`, attend un nonce 32 o (le PC le notifie quand
///    l'utilisateur clique la tuile AegisLock sur l'écran de verrouillage).
/// 3. Signe `SHA-256(nonce)` sous biométrie → `r‖s` 64 o, écrit sur `…0fec`.
///    En cas de refus/erreur biométrie → write **vide** (0 o = `BIOMETRIC_DENIED`).
///
/// La signature est produite par [WindowsSigningService] (clé Keystore
/// `aegislock_signing`, non exportable, biométrie forcée).
class WindowsUnlockService {
  /// Délai d'attente du nonce après connexion (l'utilisateur doit déclencher
  /// l'unlock côté PC). La spec PC attend la signature 30 s après la notify ;
  /// côté téléphone on laisse une fenêtre d'attente plus large du nonce lui-même.
  static const Duration _waitNonceTimeout = Duration(seconds: 60);
  static const Duration _connectTimeout   = Duration(seconds: 12);

  /// Lance le flux. [onState] reçoit chaque transition. Idempotent par appel.
  static Future<void> run({
    required String deviceId,
    required void Function(WindowsUnlockState) onState,
  }) async {
    BluetoothDevice? device;
    StreamSubscription<List<int>>? nonceSub;
    StreamSubscription<BluetoothConnectionState>? connSub;

    void emit(WindowsUnlockPhase p, [String? m]) => onState(WindowsUnlockState(p, m));

    try {
      await AegisPermissions.ensure();

      if (!await WindowsSigningService.isProvisioned()) {
        emit(WindowsUnlockPhase.failed,
            "Aucune clé de signature — ré-appairez ce PC Windows.");
        return;
      }

      emit(WindowsUnlockPhase.connecting);
      device = BluetoothDevice.fromId(deviceId);
      await device.connect(autoConnect: false).timeout(_connectTimeout);

      emit(WindowsUnlockPhase.discovering);
      final services = await device.discoverServices();

      final nonceChar = WindowsBle.findChar(
          services, WindowsBle.service, WindowsBle.charNonce);
      final sigChar = WindowsBle.findChar(
          services, WindowsBle.service, WindowsBle.charSignature);

      if (nonceChar == null || sigChar == null) {
        emit(WindowsUnlockPhase.failed,
            "PC non compatible — service de déverrouillage Windows introuvable.");
        return;
      }

      // Échec si la connexion chute pendant la fenêtre.
      final disconnected = Completer<void>();
      connSub = device.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected &&
            !disconnected.isCompleted) {
          disconnected.complete();
        }
      });

      // Attente du nonce 32 o.
      await nonceChar.setNotifyValue(true);
      final nonceCompleter = Completer<Uint8List>();
      nonceSub = nonceChar.onValueReceived.listen((value) {
        if (nonceCompleter.isCompleted) return;          // ignore un nonce déjà traité
        if (value.length == WindowsBle.nonceLen) {
          nonceCompleter.complete(Uint8List.fromList(value));
        }
      });

      emit(WindowsUnlockPhase.waitingForPc);
      final Uint8List nonce = await Future.any<Uint8List>([
        nonceCompleter.future,
        disconnected.future.then((_) =>
            throw _UnlockError("Connexion BLE perdue avant le challenge.")),
      ]).timeout(
        _waitNonceTimeout,
        onTimeout: () => throw _UnlockError(
            "Aucun challenge reçu — lancez le déverrouillage sur le PC."),
      );

      // Signature biométrique → r‖s 64 o, sinon write vide (refus).
      emit(WindowsUnlockPhase.signing);
      Uint8List signature;
      try {
        signature = await WindowsSigningService.signChallenge(nonce);
      } catch (e) {
        // Règle dure : toujours répondre. Write vide = BIOMETRIC_DENIED côté PC.
        try { await sigChar.write(Uint8List(0), withoutResponse: false); } catch (_) {}
        emit(WindowsUnlockPhase.failed, "Biométrie refusée ou annulée.");
        return;
      }

      emit(WindowsUnlockPhase.sending);
      await sigChar.write(signature, withoutResponse: false);
      emit(WindowsUnlockPhase.success);
    } on _UnlockError catch (e) {
      emit(WindowsUnlockPhase.failed, e.message);
    } on TimeoutException {
      emit(WindowsUnlockPhase.failed, "Délai dépassé — réessayez.");
    } catch (e) {
      emit(WindowsUnlockPhase.failed,
          "Connexion échouée — vérifiez que le PC est à portée.");
    } finally {
      await nonceSub?.cancel();
      await connSub?.cancel();
      try { await device?.disconnect(); } catch (_) {}
    }
  }
}

class _UnlockError implements Exception {
  final String message;
  _UnlockError(this.message);
}
