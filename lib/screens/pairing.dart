import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../security_service.dart';
import '../windows_ble.dart';
import '../windows_signing_service.dart';

const String _phase0ServiceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const String _phase0CharUuid    = "bf27730d-860a-4e09-889c-2d8b6a9e0fe0";
const String _aegisScanUuid     = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";

class Pairing extends StatefulWidget {
  const Pairing({super.key});
  @override
  State<Pairing> createState() => _PairingState();
}

class _PairingState extends State<Pairing> {
  static const Color _accent = Color(0xFF4067D0);

  // Synchronous gate — set before any async work, prevents multi-fire
  bool _isFinishing = false;
  _Step _step = _Step.scan;
  String _errorText = '';

  // BLE devices found during passive scan
  final Map<String, ScanResult> _nearbyDevices = {};
  StreamSubscription<List<ScanResult>>? _bleSub;

  final MobileScannerController _scannerCtrl = MobileScannerController(
    autoStart: false,
  );

  @override
  void initState() {
    super.initState();
    _startBleScan();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scannerCtrl.start();
    });
  }

  @override
  void dispose() {
    FlutterBluePlus.stopScan();
    _bleSub?.cancel();
    _scannerCtrl.dispose();
    super.dispose();
  }

  void _startBleScan() {
    _bleSub = FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      for (final r in results) {
        if (r.advertisementData.serviceUuids.contains(Guid(_aegisScanUuid))) {
          _nearbyDevices[r.device.remoteId.str] = r;
        }
      }
    });
    FlutterBluePlus.startScan(timeout: const Duration(seconds: 60));
  }

  Future<void> _finalize(String rawQrData) async {
    // Synchronous gate — prevents multiple onDetect firings
    if (_isFinishing) return;
    _isFinishing = true;

    await _scannerCtrl.stop();
    FlutterBluePlus.stopScan();
    _bleSub?.cancel();

    final String raw = rawQrData.trim();
    if (raw.isEmpty) {
      _isFinishing = false;
      _scannerCtrl.start();
      _startBleScan();
      return;
    }

    // Protocole v2 : AegisLock-<host>:<PIN>:<psk>. La psk ne quitte jamais le
    // téléphone (seuls identifiant + PIN sont écrits en GATT).
    final qr = PairingQr.parse(raw);
    final bool pskOk = qr != null && await SecurityService.validatePsk(qr.psk);
    if (qr == null || !pskOk) {
      if (mounted) {
        setState(() {
          _errorText = raw.split(':').length == 2
              ? "PC AegisLock trop ancien — mettez-le à jour puis rescannez."
              : "QR code non reconnu — scannez le QR affiché par AegisLock.";
          _step = _Step.scan;
        });
      }
      _isFinishing = false;
      _startBleScan();
      await _restartScanner();
      return;
    }
    final String identifier = qr.identifier;
    final String pin = qr.pin;

    // Pick device: strongest nearby AegisLock, fallback to saved target
    String? deviceAddress;
    String? deviceName;

    if (_nearbyDevices.isNotEmpty) {
      // Préfère le PC dont le nom correspond au QR (évite de choisir un autre
      // périphérique annonçant l'UUID AegisLock), sinon le plus fort.
      final named = _nearbyDevices.values
          .where((r) => r.device.platformName == identifier)
          .toList();
      final candidates = named.isNotEmpty ? named : _nearbyDevices.values.toList();
      final best = candidates.reduce(
        (a, b) => a.rssi > b.rssi ? a : b,
      );
      deviceAddress = best.device.remoteId.str;
      deviceName = best.device.platformName.isNotEmpty
          ? best.device.platformName
          : identifier;
    } else {
      final prefs = await SharedPreferences.getInstance();
      deviceAddress = prefs.getString('target_device_id');
      deviceName = prefs.getString('target_device_name');
    }

    if (deviceAddress == null || deviceAddress.isEmpty) {
      if (mounted) {
        setState(() {
          _errorText = "Aucun PC AegisLock trouvé — activez le Bluetooth et réessayez.";
          _step = _Step.scan;
        });
      }
      _isFinishing = false;
      _startBleScan();
      await _restartScanner();
      return;
    }

    if (mounted) setState(() { _step = _Step.connecting; _errorText = ''; });

    BluetoothDevice? device;
    StreamSubscription<List<int>>? subscription;

    try {
      device = BluetoothDevice.fromId(deviceAddress);

      // Remove stale bond — phone keeps old keys after PC-side unpair
      try {
        await device.removeBond();
        await Future.delayed(const Duration(milliseconds: 600));
      } catch (_) {}

      await device.connect(autoConnect: false).timeout(const Duration(seconds: 10));

      // Clear stale GATT cache — critical after PC-side unpair
      try { await device.clearGattCache(); } catch (_) {}

      if (mounted) setState(() => _step = _Step.discovering);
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

      // Retry discovery once if service not found (PC GATT server may need a moment)
      if (authChar == null) {
        await Future.delayed(const Duration(milliseconds: 800));
        final services2 = await device.discoverServices();
        for (final s in services2) {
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
      }

      if (authChar == null) throw Exception("service_not_found");

      if (mounted) setState(() => _step = _Step.pairing);

      await authChar.setNotifyValue(true);
      final completer = Completer<void>();
      subscription = authChar.onValueReceived.listen((value) {
        if (completer.isCompleted) return;
        final response = String.fromCharCodes(value).trim().toLowerCase();
        if (response == 'authenticated' || response == 'ok') {
          completer.complete();
        }
      });

      final payload = Uint8List.fromList('$identifier:$pin'.codeUnits);
      await authChar.write(payload, withoutResponse: false);

      await completer.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => throw TimeoutException(
          "Délai dépassé — PIN incorrect ou QR code expiré",
        ),
      );

      // PIN validé : le PC a enregistré la psk du QR, on enregistre la même.
      await SecurityService.storePsk(qr.psk);

      // Persist device + credentials (clear old first)
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('target_device_id', deviceAddress);
      await prefs.setString('target_device_name', deviceName ?? identifier);
      await prefs.remove('pairing_identifier');
      await prefs.remove('pairing_secret');
      await prefs.setString('pairing_identifier', identifier);
      await prefs.setInt('protocol_version', 2);

      // Windows : enrôler la pubKey ECDSA APRÈS le PIN. Le serveur d'enrôlement
      // (…0fe9/…0fea) n'est démarré côté PC qu'après le PIN, et uniquement sur
      // Windows. Non bloquant : un PC Linux n'expose pas ce service → on saute.
      if (mounted) setState(() => _step = _Step.enrolling);
      final bool isWindows = await _enrollWindowsPubKey(device);
      await prefs.setString('target_os', isWindows ? 'windows' : 'linux');
      await prefs.setBool('windows_enrolled', isWindows);

      if (mounted) setState(() => _step = _Step.success);
      await Future.delayed(const Duration(milliseconds: 1000));
      if (mounted) Navigator.of(context).pop();

    } on TimeoutException {
      if (mounted) {
        setState(() {
          _errorText = "PIN incorrect ou QR code expiré — réessayez.";
          _step = _Step.scan;
        });
      }
      _isFinishing = false;
      _startBleScan();
      await _restartScanner();
    } catch (e) {
      final msg = e.toString().contains('service_not_found')
          ? "Service AegisLock introuvable — vérifiez qu'il tourne sur le PC."
          : "Connexion échouée — vérifiez qu'AegisLock est lancé sur le PC.";
      if (mounted) {
        setState(() { _errorText = msg; _step = _Step.scan; });
      }
      _isFinishing = false;
      _startBleScan();
      await _restartScanner();
    } finally {
      subscription?.cancel();
      try { await device?.disconnect(); } catch (_) {}
    }
  }

  /// Enrôle la pubKey ECDSA du téléphone (+ TAG HMAC-psk) sur le PC s'il s'agit d'un PC **Windows**
  /// (détecté par la présence du service GATT `…0fe9`). Réutilise la connexion de
  /// l'appairage. Retourne `true` si le PC est Windows et la pubKey a été écrite.
  ///
  /// Non bloquant : toute erreur (ou PC Linux) retourne `false` — l'appairage
  /// QR/PIN a déjà réussi et ne doit pas échouer. Miroir de `_on_pubkey_enroll_error`
  /// côté desktop. Voir DESKTOP_INTERACTIONS.md §Windows.
  Future<bool> _enrollWindowsPubKey(BluetoothDevice device) async {
    try {
      // Le serveur d'enrôlement démarre côté PC juste après le PIN : re-découvrir
      // quelques secondes. Un PC Linux n'exposera jamais …0fe9 → on sort vite.
      BluetoothCharacteristic? enrollChar;
      for (int attempt = 0; attempt < 4; attempt++) {
        final services = await device.discoverServices();
        enrollChar = WindowsBle.findChar(
            services, WindowsBle.service, WindowsBle.charEnrollment);
        if (enrollChar != null) break;
        await Future.delayed(const Duration(milliseconds: 700));
      }
      if (enrollChar == null) return false; // PC Linux ou service indisponible

      // pubKey(65) || HMAC(psk, "AegisLock-ENROLL-v1" || pubKey) : sans ce TAG le PC
      // refuse la clé (un tiers à portée ne peut pas enrôler la sienne).
      final payload = await WindowsSigningService.buildEnrollPayload();
      await enrollChar.write(payload, withoutResponse: false);
      return true;
    } catch (_) {
      return false; // best-effort, ne bloque jamais l'appairage
    }
  }

  Future<void> _restartScanner() async {
    await Future.delayed(const Duration(milliseconds: 300));
    if (mounted) _scannerCtrl.start();
  }

  bool get _isLoading => _step != _Step.scan;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [

          // ── Camera — always mounted, never removed ────────────────
          MobileScanner(
            controller: _scannerCtrl,
            fit: BoxFit.cover,
            onDetect: (capture) {
              // Synchronous gate first — MobileScanner fires onDetect repeatedly
              if (_isFinishing) return;
              if (_isLoading) return;
              final barcodes = capture.barcodes;
              if (barcodes.isNotEmpty) {
                _finalize(barcodes.first.rawValue ?? '');
              }
            },
          ),

          // ── Dark overlay when processing ──────────────────────────
          if (_isLoading)
            Container(color: Colors.black.withOpacity(0.88)),

          // ── Processing steps ──────────────────────────────────────
          if (_isLoading)
            _LoadingView(step: _step),

          // ── Gradients (scan mode) ─────────────────────────────────
          if (!_isLoading) ...[
            Positioned(
              top: 0, left: 0, right: 0,
              child: Container(
                height: 130,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xDD000000), Colors.transparent],
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: Container(
                height: 180,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xDD000000), Colors.transparent],
                  ),
                ),
              ),
            ),
          ],

          // ── QR frame ─────────────────────────────────────────────
          if (!_isLoading)
            const Center(child: _QrFrameOverlay()),

          // ── Top bar ───────────────────────────────────────────────
          Positioned(
            top: 0, left: 0, right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: () => Navigator.pop(context),
                      child: Container(
                        width: 38, height: 38,
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.45),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: Colors.white.withOpacity(0.15)),
                        ),
                        child: const Icon(Icons.arrow_back_ios_new,
                            color: Colors.white70, size: 15),
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Text(
                      "Appairage",
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                    const Spacer(),
                    // BLE device indicator
                    if (!_isLoading)
                      AnimatedOpacity(
                        opacity: _nearbyDevices.isNotEmpty ? 1.0 : 0.4,
                        duration: const Duration(milliseconds: 300),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.45),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: _nearbyDevices.isNotEmpty
                                  ? _accent.withOpacity(0.4)
                                  : Colors.white.withOpacity(0.15),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 5, height: 5,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _nearbyDevices.isNotEmpty
                                      ? _accent
                                      : Colors.white38,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _nearbyDevices.isNotEmpty
                                    ? "${_nearbyDevices.length} PC"
                                    : "scan…",
                                style: TextStyle(
                                  color: _nearbyDevices.isNotEmpty
                                      ? _accent
                                      : Colors.white38,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),

          // ── Bottom status ─────────────────────────────────────────
          if (!_isLoading)
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    child: _errorText.isNotEmpty
                        ? _ErrorChip(
                            text: _errorText,
                            key: const ValueKey('err'),
                            onDismiss: () =>
                                setState(() => _errorText = ''),
                          )
                        : const _InfoChip(key: ValueKey('info')),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── Step enum ──────────────────────────────────────────────────────────────

enum _Step { scan, connecting, discovering, pairing, enrolling, success }

// ── Loading view ───────────────────────────────────────────────────────────

class _LoadingView extends StatelessWidget {
  const _LoadingView({required this.step});
  final _Step step;

  static const Color _accent = Color(0xFF4067D0);

  static const _steps = [
    (icon: Icons.bluetooth_searching,  label: 'Connexion'),
    (icon: Icons.manage_search_outlined, label: 'Découverte'),
    (icon: Icons.lock_person_outlined, label: 'Appairage'),
    (icon: Icons.vpn_key_outlined,     label: 'Clé'),
    (icon: Icons.check_circle_outline, label: 'Succès'),
  ];

  int get _stepIndex => switch (step) {
    _Step.connecting  => 0,
    _Step.discovering => 1,
    _Step.pairing     => 2,
    _Step.enrolling   => 3,
    _Step.success     => 4,
    _Step.scan        => 0,
  };

  @override
  Widget build(BuildContext context) {
    final idx    = _stepIndex;
    final isDone = step == _Step.success;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          width: 72, height: 72,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _accent.withOpacity(isDone ? 0.14 : 0.07),
            border: Border.all(
              color: _accent.withOpacity(isDone ? 0.55 : 0.28),
              width: 1.5,
            ),
          ),
          child: isDone
              ? const Icon(Icons.check, color: _accent, size: 30)
              : const CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: _accent,
                ),
        ),
        const SizedBox(height: 36),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(_steps.length, (i) {
            final done    = i < idx || isDone;
            final current = i == idx && !isDone;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                children: [
                  Container(
                    width: 30, height: 30,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done || current
                          ? _accent.withOpacity(0.1)
                          : Colors.white.withOpacity(0.03),
                      border: Border.all(
                        color: done
                            ? _accent
                            : current
                                ? _accent.withOpacity(0.55)
                                : Colors.white.withOpacity(0.1),
                      ),
                    ),
                    child: Icon(
                      done ? Icons.check : _steps[i].icon,
                      size: 13,
                      color: done || current ? _accent : Colors.white24,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    _steps[i].label,
                    style: TextStyle(
                      color: done || current ? _accent : Colors.white24,
                      fontSize: 10,
                      fontWeight:
                          current ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ],
              ),
            );
          }),
        ),
      ],
    );
  }
}

// ── QR frame ──────────────────────────────────────────────────────────────

class _QrFrameOverlay extends StatelessWidget {
  const _QrFrameOverlay();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 230, height: 230,
      child: CustomPaint(painter: _CornerPainter()),
    );
  }
}

class _CornerPainter extends CustomPainter {
  static const Color _accent = Color(0xFF4067D0);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _accent
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    const d = 32.0;
    canvas.drawLine(Offset(0, d), Offset.zero, paint);
    canvas.drawLine(Offset.zero, Offset(d, 0), paint);
    canvas.drawLine(Offset(size.width - d, 0), Offset(size.width, 0), paint);
    canvas.drawLine(Offset(size.width, 0), Offset(size.width, d), paint);
    canvas.drawLine(Offset(0, size.height - d), Offset(0, size.height), paint);
    canvas.drawLine(Offset(0, size.height), Offset(d, size.height), paint);
    canvas.drawLine(Offset(size.width - d, size.height),
        Offset(size.width, size.height), paint);
    canvas.drawLine(Offset(size.width, size.height),
        Offset(size.width, size.height - d), paint);
  }

  @override
  bool shouldRepaint(_) => false;
}

// ── Chips ──────────────────────────────────────────────────────────────────

class _InfoChip extends StatelessWidget {
  const _InfoChip({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.6),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.1)),
      ),
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.qr_code_scanner, color: Colors.white38, size: 16),
          SizedBox(width: 10),
          Text(
            "Pointez vers le QR code affiché sur le PC",
            style: TextStyle(color: Colors.white60, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _ErrorChip extends StatelessWidget {
  const _ErrorChip(
      {super.key, required this.text, required this.onDismiss});
  final String text;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: Colors.red.withOpacity(0.18),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.red.withOpacity(0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Colors.redAccent, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Colors.redAccent, fontSize: 12, height: 1.4),
            ),
          ),
          GestureDetector(
            onTap: onDismiss,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.close,
                  color: Colors.redAccent.withOpacity(0.5), size: 14),
            ),
          ),
        ],
      ),
    );
  }
}
