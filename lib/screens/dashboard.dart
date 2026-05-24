import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../security_service.dart';
import '../auth_grace.dart';

const String _serviceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const Color _accent = Color(0xFF4067D0);
const Color _bg     = Color(0xFF0F1117);
const Color _card   = Color(0xFF161920);

// ── Event history ─────────────────────────────────────────────────────────

class _LockEvent {
  final String type;
  final bool auto;
  final DateTime time;

  const _LockEvent({required this.type, required this.auto, required this.time});

  Map<String, dynamic> toJson() => {
    'type': type, 'auto': auto, 'ts': time.millisecondsSinceEpoch,
  };

  static _LockEvent fromJson(Map<String, dynamic> j) => _LockEvent(
    type: j['type'] as String,
    auto: j['auto'] as bool? ?? false,
    time: DateTime.fromMillisecondsSinceEpoch(j['ts'] as int),
  );

  String get label => type == 'lock'
      ? (auto ? 'Verrou auto' : 'Verrou manuel')
      : 'Déverrouillage';

  IconData get icon => type == 'lock'
      ? (auto ? Icons.sensors_outlined : Icons.lock_outline)
      : Icons.lock_open_outlined;

  Color get color => type == 'lock' ? _accent : Colors.redAccent;

  String get relativeTime {
    final diff = DateTime.now().difference(time);
    if (diff.inSeconds < 60) return '${diff.inSeconds}s';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min';
    if (diff.inHours < 24)   return '${diff.inHours} h';
    return '${diff.inDays} j';
  }
}

// ── Page ──────────────────────────────────────────────────────────────────

class DashboardPage extends StatefulWidget {
  final void Function(VoidCallback refresh)? onRegisterRefresh;
  const DashboardPage({super.key, this.onRegisterRefresh});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with SingleTickerProviderStateMixin {

  String? _targetDeviceAddress;
  String? _targetDeviceName;
  String? _pairingIdentifier;
  String? _pairingPin;
  String  _displayName        = "AegisPhone";
  String  _desktopPayloadMode = 'id_pin';

  final LocalAuthentication _auth = LocalAuthentication();
  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();

  bool    _disposed     = false;
  bool    _isLocking    = false;
  String? _activeCommand;
  String? _lastError;

  List<_LockEvent> _events = [];
  static const int _maxEvents = 10;

  late final AnimationController _pulse;
  late final Animation<double>   _pulseAnim;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
      ..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.97, end: 1.03)
        .animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut));
    _loadPrefs();
    _loadEvents();
    widget.onRegisterRefresh?.call(_loadPrefs);
  }

  @override
  void dispose() {
    _disposed = true;
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final legacyPin = prefs.containsKey('pairing_secret');
    setState(() {
      _targetDeviceAddress = prefs.getString('target_device_id');
      _targetDeviceName    = prefs.getString('target_device_name');
      _pairingIdentifier   = prefs.getString('pairing_identifier') ??
          (legacyPin ? 'telephone' : null);
      _pairingPin          = prefs.getString('pairing_secret');
      _displayName         = prefs.getString('display_name') ?? "AegisPhone";
      _desktopPayloadMode  = prefs.getString('desktop_payload_mode') ?? 'id_pin';
    });
  }

  Future<void> _loadEvents() async {
    final prefs = await SharedPreferences.getInstance();
    final raw   = prefs.getString('lock_events');
    if (raw == null || raw.isEmpty) return;
    try {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      if (!_disposed && mounted) setState(() => _events = list.map(_LockEvent.fromJson).toList());
    } catch (_) {}
  }

  Future<void> _addEvent(String type, {bool auto = false}) async {
    final event   = _LockEvent(type: type, auto: auto, time: DateTime.now());
    final updated = [event, ..._events].take(_maxEvents).toList();
    if (!_disposed && mounted) setState(() => _events = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('lock_events', jsonEncode(updated.map((e) => e.toJson()).toList()));
  }

  Future<void> _sendCommand(String command, {bool auto = false}) async {
    if (_isLocking || _disposed) return;

    if (command == 'unlock' && !AuthGrace.withinGrace) {
      bool ok = false;
      try {
        ok = await _auth.authenticate(
          localizedReason: 'Empreinte requise pour déverrouiller le PC',
          biometricOnly: true,
        );
      } catch (_) {}
      if (!ok || _disposed || !mounted) return;
      AuthGrace.record();
    }

    if (_disposed || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    void snack(String msg, Color color) {
      messenger.showSnackBar(SnackBar(
        content: Text(msg, style: const TextStyle(fontSize: 13)),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 100),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ));
    }

    final addr = _targetDeviceAddress;
    final id   = _pairingIdentifier;

    if (addr == null || addr.isEmpty) {
      snack("Aucune cible — sélectionnez le PC dans Sonar.", Colors.redAccent);
      return;
    }
    if (id == null || id.isEmpty) {
      snack("Appairage manquant — scannez le QR code dans Config.", Colors.redAccent);
      return;
    }

    HapticFeedback.mediumImpact();
    if (!mounted) return;
    setState(() { _isLocking = true; _activeCommand = command; _lastError = null; });

    try { await _peripheral.stop(); } catch (_) {}

    try {
      final Uint8List mfr = await SecurityService.buildEncryptedManufacturerData(
        deviceAddress: addr,
        identifier: id,
        command: command,
      );
      if (_disposed) return;

      // Ensure the advertiser is free before starting — stop + brief pause,
      // then retry once if the stack still reports busy.
      try { await _peripheral.stop(); } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 150));

      for (int attempt = 0; attempt < 2; attempt++) {
        try {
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
          break;
        } catch (e) {
          final msg = e.toString().toLowerCase();
          if (attempt == 0 && (msg.contains('advertis') || msg.contains('already'))) {
            try { await _peripheral.stop(); } catch (_) {}
            await Future.delayed(const Duration(milliseconds: 700));
            continue;
          }
          rethrow;
        }
      }

      await Future.delayed(const Duration(milliseconds: 2000));
      try { await _peripheral.stop(); } catch (_) {}

      HapticFeedback.lightImpact();
      await _addEvent(command, auto: auto);
      if (!_disposed && auto) snack("Verrou automatique envoyé.", _accent);
    } catch (e) {
      try { await _peripheral.stop(); } catch (_) {}
      HapticFeedback.vibrate();
      if (!_disposed) {
        final friendly = _friendlyError(e.toString());
        if (mounted) setState(() => _lastError = friendly);
      }
    } finally {
      if (!_disposed && mounted) setState(() { _isLocking = false; _activeCommand = null; });
    }
  }

  String _friendlyError(String raw) {
    if (raw.contains('characteristic not found')) return "Appairage expiré — réappairez dans Config.";
    if (raw.contains('status=147') || raw.contains('CONN_FAIL')) return "Connexion BLE occupée — réessayez.";
    if (raw.contains('timeout') || raw.contains('Timeout')) return "PC ne répond pas — réessayez.";
    if (raw.contains('advertise') || raw.contains('Advertise')) return "Bluetooth occupé — réessayez.";
    if (raw.contains('connection failed') || raw.contains('GATT')) return "Connexion BLE échouée — réessayez.";
    return "Erreur — réessayez.";
  }

  @override
  Widget build(BuildContext context) {
    final bool ready  = _targetDeviceAddress != null;
    final bool active = _isLocking;

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
              child: Row(
                children: [
                  Icon(Icons.shield_outlined,
                      color: active ? _accent : _accent.withOpacity(0.55), size: 20),
                  const SizedBox(width: 10),
                  const Text(
                    "Aegis Lock",
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: (active ? _accent : ready ? _accent : Colors.white24)
                          .withOpacity(0.1),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: (active ? _accent : ready ? _accent : Colors.white24)
                            .withOpacity(0.25),
                      ),
                    ),
                    child: Text(
                      active ? "Envoi…" : ready ? "Prêt" : "Hors ligne",
                      style: TextStyle(
                        color: active ? _accent : ready ? _accent : Colors.white38,
                        fontSize: 11,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 32, 20, 20),
                child: Column(
                  children: [
                    // ── Lock button ──────────────────────────────────
                    Center(
                      child: ScaleTransition(
                        scale: active ? _pulseAnim : const AlwaysStoppedAnimation(1.0),
                        child: GestureDetector(
                          onTap: (_isLocking || !ready) ? null : () => _sendCommand('lock'),
                          child: Container(
                            width: 160, height: 160,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _card,
                              border: Border.all(
                                color: active
                                    ? _accent
                                    : ready
                                        ? _accent.withOpacity(0.28)
                                        : Colors.white.withOpacity(0.07),
                                width: active ? 1.5 : 1,
                              ),
                              boxShadow: active
                                  ? [BoxShadow(
                                      color: _accent.withOpacity(0.16),
                                      blurRadius: 24,
                                      spreadRadius: 2,
                                    )]
                                  : [],
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  active ? Icons.lock_clock_outlined : Icons.lock_outline,
                                  size: 44,
                                  color: active
                                      ? _accent
                                      : ready ? Colors.white70 : Colors.white24,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  active && _activeCommand == 'lock'
                                      ? "En cours…"
                                      : "Verrouiller",
                                  style: TextStyle(
                                    color: active ? _accent : ready ? Colors.white54 : Colors.white24,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // ── Unlock button ────────────────────────────────
                    GestureDetector(
                      onTap: (ready && !_isLocking) ? () => _sendCommand('unlock') : null,
                      child: Opacity(
                        opacity: (ready && !_isLocking) ? 1.0 : 0.35,
                        child: Container(
                          height: 50,
                          decoration: BoxDecoration(
                            color: _card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white.withOpacity(0.08)),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                active && _activeCommand == 'unlock'
                                    ? Icons.lock_clock_outlined
                                    : Icons.lock_open_outlined,
                                color: Colors.white38,
                                size: 17,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                active && _activeCommand == 'unlock'
                                    ? "En cours…"
                                    : "Déverrouiller",
                                style: const TextStyle(
                                  color: Colors.white38,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 20),

                    // ── Error chip ───────────────────────────────────
                    if (_lastError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                          decoration: BoxDecoration(
                            color: Colors.red.withOpacity(0.07),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.red.withOpacity(0.18)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.error_outline, color: Colors.redAccent, size: 13),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _lastError!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                                ),
                              ),
                              GestureDetector(
                                onTap: () => setState(() => _lastError = null),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(Icons.close,
                                      color: Colors.redAccent.withOpacity(0.5), size: 13),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                    // ── Target device ────────────────────────────────
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                      decoration: BoxDecoration(
                        color: _card,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white.withOpacity(0.07)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.computer_outlined, color: Colors.white30, size: 16),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _targetDeviceAddress != null
                                ? Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _targetDeviceName?.isNotEmpty == true
                                            ? _targetDeviceName!
                                            : "PC-AEGIS",
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _targetDeviceAddress!,
                                        style: TextStyle(
                                          color: Colors.white.withOpacity(0.25),
                                          fontFamily: 'monospace',
                                          fontSize: 10,
                                        ),
                                      ),
                                    ],
                                  )
                                : Text(
                                    "Aucune cible — allez dans Sonar",
                                    style: TextStyle(
                                        color: Colors.white.withOpacity(0.25), fontSize: 12),
                                  ),
                          ),
                          if (_targetDeviceAddress != null)
                            Container(
                              width: 8, height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _pairingIdentifier != null
                                    ? _accent.withOpacity(0.7)
                                    : Colors.redAccent.withOpacity(0.6),
                              ),
                            ),
                        ],
                      ),
                    ),

                    // ── History ──────────────────────────────────────
                    if (_events.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: _card,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white.withOpacity(0.07)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.history, color: Colors.white30, size: 13),
                                const SizedBox(width: 7),
                                Text(
                                  "Historique",
                                  style: TextStyle(
                                      color: Colors.white38, fontSize: 11,
                                      fontWeight: FontWeight.w500),
                                ),
                                const Spacer(),
                                Text(
                                  "${_events.length} actions",
                                  style: TextStyle(
                                      color: Colors.white.withOpacity(0.18), fontSize: 10),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            ...(_events.take(5).map((e) => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(
                                children: [
                                  Container(
                                    width: 26, height: 26,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: e.color.withOpacity(0.07),
                                      border: Border.all(color: e.color.withOpacity(0.2)),
                                    ),
                                    child: Icon(e.icon, size: 12, color: e.color),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(e.label,
                                        style: const TextStyle(
                                            color: Colors.white70, fontSize: 12)),
                                  ),
                                  Text(
                                    "il y a ${e.relativeTime}",
                                    style: TextStyle(
                                        color: Colors.white.withOpacity(0.22), fontSize: 11),
                                  ),
                                ],
                              ),
                            ))),
                          ],
                        ),
                      ),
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
}
