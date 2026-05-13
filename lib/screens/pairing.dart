import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Phase 0 — Pairing (plaintext auth handshake)
const String _phase0ServiceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const String _phase0CharUuid    = "bf27730d-860a-4e09-889c-2d8b6a9e0fe0";

class Pairing extends StatefulWidget {
  const Pairing({super.key});

  @override
  State<Pairing> createState() => _PairingState();
}

class _PairingState extends State<Pairing> {
  bool _isFinishing = false;
  bool _isLoading = false;
  String _statusText = "POINTEZ VERS LE QR CODE DU PC";

  void _finalize(String rawQrData) async {
    if (_isFinishing) return;
    _isFinishing = true;

    final String raw = rawQrData.trim();
    if (raw.isEmpty) {
      _isFinishing = false;
      return;
    }

    // Desktop format: "{identifier}:{PIN}" — take first segment as identifier,
    // everything after the first colon as pin (PIN itself may contain colons).
    String identifier;
    String pin;
    if (raw.contains(':')) {
      final parts = raw.split(':');
      identifier = parts.first.trim();
      pin = parts.sublist(1).join(':').trim();
    } else {
      identifier = 'telephone';
      pin = raw;
    }

    final prefs = await SharedPreferences.getInstance();
    final deviceAddress = prefs.getString('target_device_id');

    if (deviceAddress == null || deviceAddress.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "Aucune cible sélectionnée.\nAllez dans SONAR et sélectionnez le PC d'abord.",
            ),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      _isFinishing = false;
      return;
    }

    if (mounted) setState(() { _isLoading = true; _statusText = "CONNEXION AU PC..."; });

    BluetoothDevice? device;
    StreamSubscription<List<int>>? subscription;

    try {
      device = BluetoothDevice.fromId(deviceAddress);
      await device.connect(autoConnect: false).timeout(const Duration(seconds: 8));

      if (mounted) setState(() => _statusText = "DÉCOUVERTE DES SERVICES...");
      final services = await device.discoverServices();

      BluetoothCharacteristic? authChar;
      for (final s in services) {
        if (s.uuid.toString().toLowerCase() == _phase0ServiceUuid.toLowerCase()) {
          for (final c in s.characteristics) {
            if (c.uuid.toString().toLowerCase() == _phase0CharUuid.toLowerCase()) {
              authChar = c;
              break;
            }
          }
        }
        if (authChar != null) break;
      }

      if (authChar == null) {
        throw Exception(
          "Caractéristique d'appairage introuvable.\n"
          "Assurez-vous que AegisLock desktop est lancé.\n"
          "(attendu : service $_phase0ServiceUuid\n char $_phase0CharUuid)",
        );
      }

      if (mounted) setState(() => _statusText = "APPAIRAGE EN COURS...");

      // Subscribe to notifications before writing (avoid race).
      await authChar.setNotifyValue(true);

      final completer = Completer<void>();
      subscription = authChar.onValueReceived.listen((value) {
        if (completer.isCompleted) return;
        final response = String.fromCharCodes(value).trim().toLowerCase();
        if (response.contains('authenticated') || response == 'ok') {
          completer.complete();
        }
      });

      // Phase 0 payload: "{identifier}:{pin}" UTF-8 plaintext
      final payload = Uint8List.fromList('$identifier:$pin'.codeUnits);
      await authChar.write(payload, withoutResponse: false);

      await completer.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw TimeoutException(
          "Délai dépassé — PIN incorrect ou QR code expiré",
        ),
      );

      // Save identifier (crypto anchor) and PIN separately.
      await prefs.setString('pairing_identifier', identifier);
      await prefs.setString('pairing_secret', pin);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "Appairage réussi !\nIdentifiant : $identifier",
              style: const TextStyle(fontFamily: 'monospace'),
            ),
            backgroundColor: Colors.green,
          ),
        );
        Navigator.of(context).pop();
      }
    } on TimeoutException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Échec d'appairage : ${e.message}"),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      _isFinishing = false;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Échec d'appairage : $e"),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
      _isFinishing = false;
    } finally {
      subscription?.cancel();
      try { await device?.disconnect(); } catch (_) {}
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusText = "POINTEZ VERS LE QR CODE DU PC";
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        appBar: AppBar(title: const Text("SCANNER LE PC"), backgroundColor: Colors.black),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const CircularProgressIndicator(color: Color(0xFF64FFDA)),
              const SizedBox(height: 24),
              Text(
                _statusText,
                style: const TextStyle(color: Colors.white70, fontFamily: 'monospace'),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text("SCANNER LE PC"), backgroundColor: Colors.black),
      body: Stack(
        children: [
          MobileScanner(
            onDetect: (capture) {
              final barcodes = capture.barcodes;
              if (barcodes.isNotEmpty) _finalize(barcodes.first.rawValue ?? "");
            },
          ),
          Positioned(
            bottom: 30,
            left: 0,
            right: 0,
            child: Center(
              child: Text(
                _statusText,
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'monospace',
                  shadows: [Shadow(color: Colors.black, blurRadius: 6)],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
