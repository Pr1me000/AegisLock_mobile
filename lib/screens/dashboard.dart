import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../security_service.dart';
import '../background_lock_service.dart';

const String _serviceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const Color _cyan = Color(0xFF64FFDA);
const Color _bg   = Color(0xFF0F1115);
const Color _card = Color(0xFF161920);

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with SingleTickerProviderStateMixin {

  // ── Prefs ─────────────────────────────────────────────────────────
  String? _targetDeviceAddress;
  String? _pairingIdentifier;
  String? _pairingPin;
  String  _displayName = "AegisPhone";
  String  _desktopPayloadMode = 'id_pin';
  double  _seuil = -70.0;
  bool    _autoLockEnabled = false;

  // ── Biometric ────────────────────────────────────────────────────
  final LocalAuthentication _auth = LocalAuthentication();

  // ── Runtime ───────────────────────────────────────────────────────
  bool    _disposed  = false;   // set before super.dispose() — guards all async callbacks
  bool    _isLocking = false;
  String? _activeCommand;      // 'lock' | 'unlock' | null
  String? _lastError;
  int?    _currentRssi;
  bool    _autoLockTriggered = false;

  StreamSubscription<List<ScanResult>>? _scanSub;
  Timer?  _scanRestartTimer;

  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();

  // ── Animation (pulse du bouton pendant l'envoi) ───────────────────
  late final AnimationController _pulse;
  late final Animation<double>   _pulseAnim;

  // ─────────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))
      ..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.97, end: 1.03)
        .animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut));
    _loadPrefs();
  }

  @override
  void dispose() {
    _disposed = true;   // must be first — stops all async callbacks from touching the tree
    _pulse.dispose();
    _stopScan();
    super.dispose();
  }

  // ── Prefs ─────────────────────────────────────────────────────────
  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final legacyPin = prefs.containsKey('pairing_secret');
    final wasAutoLock = _autoLockEnabled;
    setState(() {
      _targetDeviceAddress = prefs.getString('target_device_id');
      _pairingIdentifier   = prefs.getString('pairing_identifier') ??
          (legacyPin ? 'telephone' : null);
      _pairingPin          = prefs.getString('pairing_secret');
      _displayName         = prefs.getString('display_name') ?? "AegisPhone";
      _desktopPayloadMode  = prefs.getString('desktop_payload_mode') ?? 'id_pin';
      _seuil               = prefs.getDouble('auto_lock_threshold') ?? -70.0;
      _autoLockEnabled     = prefs.getBool('auto_lock_enabled') ?? false;
    });
    if (_autoLockEnabled && !wasAutoLock) {
      _startScan();
      _syncBackgroundService();
    }
    if (!_autoLockEnabled && wasAutoLock) {
      _stopScan();
      BackgroundLockService.stop().ignore();
    }
  }

  // ── Auto-lock BLE scan ────────────────────────────────────────────
  // Scan runs indefinitely (no timeout) to avoid generating extra start/stop
  // events. Android limits scan registrations to 5 per 30 s across the whole
  // app (FBP + background service share the same quota).
  void _startScan() {
    _scanSub?.cancel();
    _scanRestartTimer?.cancel();

    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      if (_disposed || !mounted) return;
      for (final r in results) {
        if (r.device.remoteId.str != _targetDeviceAddress) continue;
        final rssi = r.rssi;
        setState(() => _currentRssi = rssi);

        if (rssi >= _seuil && _autoLockTriggered) {
          setState(() => _autoLockTriggered = false);
        }
        if (rssi < _seuil && !_autoLockTriggered && !_isLocking) {
          setState(() => _autoLockTriggered = true);
          _sendCommand('lock', auto: true);
        }
      }
    });

    // No timeout — scan runs until explicitly stopped.
    FlutterBluePlus.startScan(continuousUpdates: true);
  }

  void _stopScan() {
    _scanRestartTimer?.cancel();
    _scanSub?.cancel();
    _scanSub = null;
    FlutterBluePlus.stopScan();
    if (!_disposed && mounted) setState(() { _currentRssi = null; });
  }

  Future<void> _toggleAutoLock(bool val) async {
    if (val) {
      // Ask for battery optimization exemption before starting.
      // Without it, Android kills the foreground service when the screen locks.
      final exempt = await BackgroundLockService.isBatteryOptimizationDisabled();
      if (!exempt) {
        await BackgroundLockService.requestDisableBatteryOptimization();
        // Small delay so the system dialog has time to be dismissed
        await Future.delayed(const Duration(milliseconds: 500));
      }
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_lock_enabled', val);
    if (!mounted) return;
    setState(() { _autoLockEnabled = val; _autoLockTriggered = false; });

    if (val) {
      _startScan();
      _syncBackgroundService();
    } else {
      _stopScan();
      BackgroundLockService.stop().ignore();
    }
  }

  Future<void> _saveThreshold(double val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('auto_lock_threshold', val);
    // Push updated threshold to background service if running
    if (_autoLockEnabled) _syncBackgroundService(threshold: val.toInt());
  }

  /// Start (or refresh) the background foreground service with current settings.
  void _syncBackgroundService({int? threshold}) {
    final addr = _targetDeviceAddress;
    final id   = _pairingIdentifier;
    if (addr == null || addr.isEmpty || id == null || id.isEmpty) return;
    BackgroundLockService.start(
      targetAddress: addr,
      identifier:    id,
      threshold:     threshold ?? _seuil.toInt(),
    ).ignore();
  }

  // ── Envoi de commande BLE chiffrée ────────────────────────────────
  Future<void> _sendCommand(String command, {bool auto = false}) async {
    if (_isLocking || _disposed) return;

    // Biometric guard — unlock only (lock must remain instant)
    if (command == 'unlock') {
      bool ok = false;
      try {
        ok = await _auth.authenticate(localizedReason: 'Confirmez pour déverrouiller le PC');
      } catch (_) {}
      if (!ok || _disposed || !mounted) return;
    }

    await _loadPrefs();
    if (_disposed || !mounted) return;

    // Capture BEFORE any await — ScaffoldMessengerState outlives this widget
    // and stays valid even after dispose(). Safe to call on it anytime.
    final messenger = ScaffoldMessenger.of(context);
    void snack(String msg, Color color) {
      messenger.showSnackBar(SnackBar(
        content: Text(msg, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
      ));
    }

    final addr = _targetDeviceAddress;
    final id   = _pairingIdentifier;
    final pin  = _pairingPin;

    if (addr == null || addr.isEmpty) {
      snack("Aucune cible — sélectionnez le PC dans l'onglet SONAR.", Colors.redAccent);
      return;
    }
    if (id == null || id.isEmpty) {
      snack("Appairage manquant — scannez le QR code du PC.", Colors.redAccent);
      return;
    }


    if (!mounted) return;
    setState(() { _isLocking = true; _activeCommand = command; _lastError = null; });

    // Stop FBP scan before advertising: Android cannot reliably scan and
    // advertise simultaneously. If we don't stop first, the OS silently kills
    // the scan, FBP tries to re-register in a loop, and both FBP + the
    // background service hit the 5-starts-per-30s quota → errorCode=1.
    final wasScanning = _scanSub != null;
    if (wasScanning) FlutterBluePlus.stopScan();

    await _peripheral.stop();

    try {
      final Uint8List mfr = await SecurityService.buildEncryptedManufacturerData(
        deviceAddress: addr,
        identifier: id,
        command: command,
      );
      if (_disposed) return;

      await _peripheral.start(
        advertiseData: AdvertiseData(
          serviceUuid: _serviceUuid,
          localName: _displayName,
          manufacturerId: 0xFFFF,
          manufacturerData: mfr,
        ),
        advertiseSettings: AdvertiseSettings(
          advertiseMode: AdvertiseMode.advertiseModeLowLatency,
          txPowerLevel: AdvertiseTxPower.advertiseTxPowerHigh,
          connectable: false,
        ),
      );

      await Future.delayed(const Duration(seconds: 3));
      await _peripheral.stop();

      if (!_disposed && auto) snack("Verrou automatique envoyé.", _cyan);
    } catch (e) {
      await _peripheral.stop();
      if (!_disposed) {
        if (mounted) setState(() => _lastError = e.toString());
        snack("Échec '$command' : $e", Colors.redAccent);
      }
    } finally {
      if (!_disposed && mounted) setState(() { _isLocking = false; _activeCommand = null; });
      // Restart FBP scan after advertising window (1 s grace period so the
      // BT stack has time to release the advertiser before we register a scanner).
      if (!_disposed && wasScanning && _autoLockEnabled) {
        _scanRestartTimer = Timer(const Duration(seconds: 1), () {
          if (!_disposed && mounted && _autoLockEnabled) {
            FlutterBluePlus.startScan(continuousUpdates: true);
          }
        });
      }
    }
  }

  // Only used for synchronous (non-async-gap) snackbars in callbacks
  // that fire while the widget is guaranteed to still be mounted.
  void _snack(String msg, Color color) {
    if (_disposed || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
    ));
  }

  // ── Helpers RSSI ──────────────────────────────────────────────────
  int get _rssiStrength {
    final r = _currentRssi;
    if (r == null) return 0;
    if (r >= -50) return 4;
    if (r >= -65) return 3;
    if (r >= -75) return 2;
    if (r >= -85) return 1;
    return 0;
  }

  Color get _rssiColor {
    final s = _rssiStrength;
    if (s >= 3) return _cyan;
    if (s == 2) return Colors.orange;
    return Colors.red;
  }

  // ═════════════════════════════════════════════════════════════════
  // BUILD
  // ═════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    final bool ready = _targetDeviceAddress != null;

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          children: [
            _Header(
              ready: ready,
              isLocking: _isLocking,
              rssi: _currentRssi,
              rssiStrength: _rssiStrength,
              rssiColor: _rssiColor,
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
                child: Column(
                  children: [
                    _buildCenterButton(ready),
                    const SizedBox(height: 20),
                    _buildUnlockRow(),
                    const SizedBox(height: 24),
                    _buildTargetCard(),
                    const SizedBox(height: 16),
                    _buildAutoLockCard(),
                    if (_lastError != null) ...[
                      const SizedBox(height: 16),
                      _buildErrorCard(),
                    ],
                    const SizedBox(height: 100),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Bouton principal LOCK ─────────────────────────────────────────
  Widget _buildCenterButton(bool ready) {
    final active = _activeCommand == 'lock';
    return Center(
      child: ScaleTransition(
        scale: active ? _pulseAnim : const AlwaysStoppedAnimation(1.0),
        child: GestureDetector(
          onTap: (_isLocking || !ready) ? null : () => _sendCommand('lock'),
          child: Container(
            width: 170,
            height: 170,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _card,
              border: Border.all(
                color: active ? _cyan : (ready ? _cyan.withAlpha(100) : Colors.white12),
                width: active ? 2 : 1.5,
              ),
              boxShadow: active
                  ? [BoxShadow(color: _cyan.withAlpha(80), blurRadius: 48, spreadRadius: 12)]
                  : ready
                      ? [BoxShadow(color: _cyan.withAlpha(25), blurRadius: 24, spreadRadius: 2)]
                      : [],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  active ? Icons.lock_clock_outlined : Icons.lock_outline,
                  size: 52,
                  color: active ? _cyan : (ready ? Colors.white : Colors.white24),
                ),
                const SizedBox(height: 10),
                Text(
                  active ? "EN COURS" : "LOCK",
                  style: TextStyle(
                    color: active ? _cyan : (ready ? Colors.white70 : Colors.white24),
                    fontSize: 11,
                    fontFamily: 'monospace',
                    letterSpacing: 3,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Bouton UNLOCK secondaire ──────────────────────────────────────
  Widget _buildUnlockRow() {
    final bool ready = _targetDeviceAddress != null && !_isLocking;
    return GestureDetector(
      onTap: ready ? () => _sendCommand('unlock') : null,
      child: Opacity(
        opacity: ready ? 1.0 : 0.35,
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white12),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.lock_open_outlined, color: Colors.white54, size: 18),
              SizedBox(width: 8),
              Text("UNLOCK",
                  style: TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                      fontFamily: 'monospace',
                      letterSpacing: 2)),
            ],
          ),
        ),
      ),
    );
  }

  // ── Carte cible ───────────────────────────────────────────────────
  Widget _buildTargetCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white10),
      ),
      child: Row(
        children: [
          Icon(Icons.computer_outlined, color: Colors.white38, size: 16),
          const SizedBox(width: 10),
          const Text("CIBLE", style: TextStyle(color: Colors.white38, fontSize: 11, fontFamily: 'monospace', letterSpacing: 1)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _targetDeviceAddress ?? "non sélectionnée",
              style: TextStyle(
                color: _targetDeviceAddress != null ? _cyan : Colors.white24,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  // ── Carte auto-lock ───────────────────────────────────────────────
  Widget _buildAutoLockCard() {
    final bool inRange = _currentRssi != null && _currentRssi! >= _seuil;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _autoLockEnabled ? _cyan.withAlpha(45) : Colors.white10,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // En-tête
          Row(
            children: [
              Icon(Icons.sensors_outlined,
                  color: _autoLockEnabled ? _cyan : Colors.white38, size: 17),
              const SizedBox(width: 8),
              const Text("VERROU AUTO",
                  style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontFamily: 'monospace',
                      letterSpacing: 1)),
              const Spacer(),
              Switch(
                value: _autoLockEnabled,
                onChanged: _toggleAutoLock,
                activeColor: _cyan,
                activeTrackColor: _cyan.withAlpha(55),
                inactiveTrackColor: Colors.white12,
                inactiveThumbColor: Colors.white24,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ],
          ),

          if (_autoLockEnabled) ...[
            const SizedBox(height: 14),

            // Indicateur de signal
            if (_currentRssi != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    _RssiBars(strength: _rssiStrength, color: _rssiColor),
                    const SizedBox(width: 8),
                    Text("$_currentRssi dBm",
                        style: TextStyle(
                            color: _rssiColor,
                            fontSize: 12,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold)),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: inRange
                            ? _cyan.withAlpha(25)
                            : Colors.red.withAlpha(25),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: inRange
                              ? _cyan.withAlpha(60)
                              : Colors.red.withAlpha(60),
                        ),
                      ),
                      child: Text(
                        inRange ? "EN RANGE" : "HORS RANGE",
                        style: TextStyle(
                            color: inRange ? _cyan : Colors.red,
                            fontSize: 9,
                            fontFamily: 'monospace',
                            letterSpacing: 1),
                      ),
                    ),
                  ],
                ),
              ),

            // Seuil
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text("SEUIL",
                    style: TextStyle(color: Colors.white38, fontSize: 11,
                        fontFamily: 'monospace', letterSpacing: 1)),
                Text("${_seuil.toInt()} dBm",
                    style: const TextStyle(
                        color: _cyan,
                        fontSize: 13,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 2),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: _cyan,
                inactiveTrackColor: const Color(0xFF252830),
                thumbColor: _cyan,
                trackHeight: 2.5,
                overlayColor: _cyan.withAlpha(30),
              ),
              child: Slider(
                value: _seuil,
                min: -100.0,
                max: -40.0,
                onChanged: (v) => setState(() => _seuil = v),
                onChangeEnd: _saveThreshold,
              ),
            ),
            const SizedBox(height: 4),

            // Statut
            Row(
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _autoLockTriggered ? Colors.orange : _cyan,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _autoLockTriggered
                      ? "Verrouillé — revenez en range pour réactiver"
                      : "Actif — verrouille si signal < ${_seuil.toInt()} dBm",
                  style: TextStyle(
                      color: _autoLockTriggered ? Colors.orange : Colors.white24,
                      fontSize: 10,
                      fontFamily: 'monospace'),
                ),
              ],
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: const Text(
                "Se verrouille automatiquement\nlorsque vous vous éloignez du PC.",
                style: TextStyle(color: Colors.white24, fontSize: 11, fontFamily: 'monospace'),
              ),
            ),
        ],
      ),
    );
  }

  // ── Carte erreur ──────────────────────────────────────────────────
  Widget _buildErrorCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.red.withAlpha(18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.withAlpha(50)),
      ),
      child: Text(
        _lastError!,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.redAccent, fontSize: 11, fontFamily: 'monospace'),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────
// Widgets réutilisables
// ─────────────────────────────────────────────────────────────────────

class _Header extends StatelessWidget {
  final bool ready;
  final bool isLocking;
  final int? rssi;
  final int rssiStrength;
  final Color rssiColor;

  const _Header({
    required this.ready,
    required this.isLocking,
    required this.rssi,
    required this.rssiStrength,
    required this.rssiColor,
  });

  @override
  Widget build(BuildContext context) {
    final String status = isLocking ? "ENVOI" : ready ? "PRÊT" : "HORS LIGNE";
    final Color statusColor = isLocking
        ? _cyan
        : ready
            ? _cyan
            : Colors.white24;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
      decoration: BoxDecoration(
        color: _card,
        border: Border(bottom: BorderSide(color: _cyan.withAlpha(25), width: 1)),
      ),
      child: Row(
        children: [
          const Icon(Icons.shield_outlined, color: _cyan, size: 20),
          const SizedBox(width: 10),
          const Text(
            "AEGIS-LOCK",
            style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                letterSpacing: 3,
                fontSize: 15,
                fontFamily: 'monospace'),
          ),
          const Spacer(),
          if (rssi != null) ...[
            _RssiBars(strength: rssiStrength, color: rssiColor),
            const SizedBox(width: 6),
          ],
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withAlpha(18),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: statusColor.withAlpha(55)),
            ),
            child: Text(
              status,
              style: TextStyle(
                  color: statusColor,
                  fontSize: 10,
                  fontFamily: 'monospace',
                  letterSpacing: 1.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _RssiBars extends StatelessWidget {
  final int strength; // 0–4
  final Color color;
  const _RssiBars({required this.strength, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(4, (i) {
        final double h = 4.0 + (i * 3.0);
        return Container(
          width: 3,
          height: h,
          margin: const EdgeInsets.only(left: 2),
          decoration: BoxDecoration(
            color: i < strength ? color : Colors.white10,
            borderRadius: BorderRadius.circular(1),
          ),
        );
      }),
    );
  }
}
