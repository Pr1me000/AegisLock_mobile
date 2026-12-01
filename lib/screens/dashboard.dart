import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:local_auth/local_auth.dart';

import '../background_lock_service.dart';
import '../security_service.dart';
import 'windows_unlock.dart';

const String _serviceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const Color _accent = Color(0xFF4F7EFF);
const Color _green  = Color(0xFF4CAF82);
const Color _bg     = Color(0xFF0B0D14);
const Color _card   = Color(0xFF111520);
const Color _border = Color(0xFF1C2035);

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

  Color get color => type == 'lock' ? _accent : _green;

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
  final VoidCallback? onNavigateToSettings;
  const DashboardPage({super.key, this.onRegisterRefresh, this.onNavigateToSettings});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {

  String? _targetDeviceAddress;
  String? _targetDeviceName;
  String? _pairingIdentifier;
  String  _displayName        = "AegisPhone";
  String  _desktopPayloadMode = 'id_pin';
  String  _targetOs           = 'linux';

  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();
  final LocalAuthentication  _auth       = LocalAuthentication();

  bool    _disposed      = false;
  bool    _isLocking     = false;
  String? _activeCommand;
  String? _lastError;

  List<_LockEvent> _events = [];
  static const int _maxEvents = 10;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
    _loadEvents();
    widget.onRegisterRefresh?.call(_loadPrefs);
  }

  @override
  void dispose() {
    _disposed = true;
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
      _displayName         = prefs.getString('display_name') ?? "AegisPhone";
      _desktopPayloadMode  = prefs.getString('desktop_payload_mode') ?? 'id_pin';
      _targetOs            = prefs.getString('target_os') ?? 'linux';
    });
    // Appairage antérieur au protocole v2 (pas de psk) : le PC refuse désormais
    // l'ancien TOKEN devinable → ré-appairage obligatoire.
    if (_pairingIdentifier != null) {
      bool hasPsk = true;
      try { hasPsk = await SecurityService.hasPsk(); } catch (_) {}
      if (!hasPsk && mounted && !_disposed) {
        setState(() => _lastError =
            "Mise à jour de sécurité : rescannez le QR du PC dans Config.");
      }
    }
  }

  /// Aiguillage du bouton « Déverrouiller » : sur un PC Windows, l'unlock passe
  /// par le challenge-response ECDSA (l'advert AES-GCM ne peut pas déverrouiller
  /// la secure desktop). Sur Linux, comportement inchangé (advert AES-GCM).
  void _onUnlockTap() {
    if (_targetOs == 'windows') {
      _openWindowsUnlock();
    } else {
      _sendCommand('unlock');
    }
  }

  Future<void> _openWindowsUnlock() async {
    final addr = _targetDeviceAddress;
    if (addr == null || addr.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text("Aucune cible — sélectionnez le PC dans Sonar.",
            style: TextStyle(fontSize: 13)),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
      ));
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WindowsUnlockScreen(
        deviceId: addr,
        deviceName: _targetDeviceName ?? 'PC-AEGIS',
      ),
    ));
  }

  Future<void> _loadEvents() async {
    final prefs = await SharedPreferences.getInstance();
    final raw   = prefs.getString('lock_events');
    if (raw == null || raw.isEmpty) return;
    try {
      final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
      if (!_disposed && mounted) {
        setState(() => _events = list.map(_LockEvent.fromJson).toList());
      }
    } catch (_) {}
  }

  Future<void> _addEvent(String type, {bool auto = false}) async {
    final event   = _LockEvent(type: type, auto: auto, time: DateTime.now());
    final updated = [event, ..._events].take(_maxEvents).toList();
    if (!_disposed && mounted) setState(() => _events = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'lock_events', jsonEncode(updated.map((e) => e.toJson()).toList()));
  }

  Future<bool> _biometricGate(String reason) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        persistAcrossBackgrounding: true,
        biometricOnly: false,
      );
    } catch (_) {
      return false;
    }
  }

  Future<void> _sendCommand(String command, {bool auto = false}) async {
    if (_isLocking || _disposed) return;
    if (!mounted) return;

    // Biométrie requise pour le déverrouillage manuel (pas pour auto-lock service)
    if (command == 'unlock' && !auto) {
      final ok = await _biometricGate('Confirmez votre identité pour déverrouiller le PC');
      if (!ok || !mounted || _disposed) return;
    }

    final messenger = ScaffoldMessenger.of(context);
    void snack(String msg, Color color) {
      messenger.showSnackBar(SnackBar(
        content: Text(msg, style: const TextStyle(fontSize: 13)),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 90),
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
    setState(() { _isLocking = true; _activeCommand = command; _lastError = null; });

    // Met en pause le beacon de présence du service le temps d'émettre la commande
    // manuelle (évite un conflit d'advertising mono-radio). No-op si auto-lock off.
    await BackgroundLockService.pauseBeacon();

    try { await _peripheral.stop(); } catch (_) {}

    try {
      final Uint8List mfr = await SecurityService.buildEncryptedManufacturerData(
        deviceAddress: addr,
        identifier: id,
        command: command,
      );
      if (_disposed) return;

      try { await _peripheral.stop(); } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 100));

      for (int attempt = 0; attempt < 3; attempt++) {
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
          if (attempt < 2 && (msg.contains('advertis') || msg.contains('already'))) {
            try { await _peripheral.stop(); } catch (_) {}
            await Future.delayed(Duration(milliseconds: attempt == 0 ? 350 : 600));
            continue;
          }
          rethrow;
        }
      }

      // 1500 ms = ~15 paquets à 100 ms/intervalle — fiable même si le scanner desktop est en gap
      await Future.delayed(const Duration(milliseconds: 1500));
      try { await _peripheral.stop(); } catch (_) {}

      HapticFeedback.lightImpact();
      await _addEvent(command, auto: auto);
      if (!_disposed && auto) snack("Verrou automatique envoyé.", _accent);

    } catch (e) {
      try { await _peripheral.stop(); } catch (_) {}
      HapticFeedback.vibrate();
      if (!_disposed && mounted) setState(() => _lastError = _friendlyError(e.toString()));
    } finally {
      await BackgroundLockService.resumeBeacon();
      if (!_disposed && mounted) {
        setState(() { _isLocking = false; _activeCommand = null; });
      }
    }
  }

  String _friendlyError(String raw) {
    if (raw.contains('psk_missing'))
      return "Mise à jour de sécurité : rescannez le QR du PC dans Config.";
    if (raw.contains('characteristic not found'))
      return "Appairage expiré — réappairez dans Config.";
    if (raw.contains('status=147') || raw.contains('CONN_FAIL'))
      return "Connexion BLE occupée — réessayez.";
    if (raw.contains('timeout') || raw.contains('Timeout'))
      return "PC ne répond pas — réessayez.";
    if (raw.contains('advertise') || raw.contains('Advertise'))
      return "Bluetooth occupé — réessayez.";
    if (raw.contains('connection failed') || raw.contains('GATT'))
      return "Connexion BLE échouée — réessayez.";
    return "Erreur — réessayez.";
  }

  // ── Widgets ───────────────────────────────────────────────────────────────

  Widget _buildDeviceCard() {
    final bool hasDevice  = _targetDeviceAddress != null;
    final bool hasPairing = _pairingIdentifier != null;
    final bool fullyReady = hasDevice && hasPairing;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Row(
        children: [
          Container(
            width: 36, height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fullyReady
                  ? _accent.withOpacity(0.1)
                  : Colors.white.withOpacity(0.04),
            ),
            child: Icon(
              Icons.computer_outlined,
              size: 17,
              color: fullyReady ? _accent.withOpacity(0.7) : Colors.white24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: hasDevice
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _targetDeviceName?.isNotEmpty == true
                            ? _targetDeviceName!
                            : "PC-AEGIS",
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 1),
                      Text(
                        _targetDeviceAddress!,
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.2),
                          fontFamily: 'monospace',
                          fontSize: 10,
                        ),
                      ),
                    ],
                  )
                : Text(
                    "Aucune cible — allez dans Config",
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.25),
                      fontSize: 12,
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 8, height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fullyReady
                  ? _accent.withOpacity(0.8)
                  : hasDevice
                      ? Colors.orange.withOpacity(0.6)
                      : Colors.white.withOpacity(0.12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final bool hasDevice = _targetDeviceAddress != null;

    final String title    = !hasDevice ? "Aucun PC configuré" : "Appairage manquant";
    final String step1    = !hasDevice
        ? "Config → Sonar : sélectionnez votre ordinateur"
        : "Config → scannez le QR code d'appairage";
    final String? step2   = !hasDevice
        ? "Config → scannez le QR code d'appairage"
        : null;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _border),
      ),
      child: Column(
        children: [
          Container(
            width: 52, height: 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _accent.withOpacity(0.07),
              border: Border.all(color: _accent.withOpacity(0.18), width: 1.5),
            ),
            child: Icon(Icons.lock_outline,
                color: _accent.withOpacity(0.5), size: 22),
          ),
          const SizedBox(height: 14),
          Text(title,
              style: const TextStyle(
                  color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          _buildStep(step1),
          if (step2 != null) ...[
            const SizedBox(height: 6),
            _buildStep(step2),
          ],
          const SizedBox(height: 18),
          GestureDetector(
            onTap: widget.onNavigateToSettings,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                color: _accent.withOpacity(0.09),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _accent.withOpacity(0.28)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text("Aller dans Config",
                      style: TextStyle(
                          color: _accent, fontSize: 13, fontWeight: FontWeight.w500)),
                  const SizedBox(width: 6),
                  Icon(Icons.arrow_forward, color: _accent, size: 14),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStep(String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 4, height: 4,
          margin: const EdgeInsets.only(top: 6, right: 8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _accent.withOpacity(0.35),
          ),
        ),
        Expanded(
          child: Text(text,
              style: TextStyle(
                  color: Colors.white.withOpacity(0.45),
                  fontSize: 12,
                  height: 1.5)),
        ),
      ],
    );
  }

  Widget _buildActionButtons() {
    return Row(
      children: [
        Expanded(child: _buildActionBtn(
          command:     'lock',
          icon:        Icons.lock_outline,
          loadingIcon: Icons.lock_clock_outlined,
          label:       "Verrouiller",
          color:       _accent,
        )),
        const SizedBox(width: 12),
        Expanded(child: _buildActionBtn(
          command:     'unlock',
          icon:        Icons.lock_open_outlined,
          loadingIcon: Icons.lock_clock_outlined,
          label:       "Déverrouiller",
          color:       _green,
        )),
      ],
    );
  }

  Widget _buildActionBtn({
    required String command,
    required IconData icon,
    required IconData loadingIcon,
    required String label,
    required Color color,
  }) {
    final bool isActive = _activeCommand == command;
    final bool enabled  = !_isLocking;

    return GestureDetector(
      onTap: enabled
          ? () => command == 'unlock' ? _onUnlockTap() : _sendCommand(command)
          : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        height: 160,
        decoration: BoxDecoration(
          color: isActive
              ? color.withOpacity(0.13)
              : color.withOpacity(0.06),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isActive ? color : color.withOpacity(0.25),
            width: isActive ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: Icon(
                isActive ? loadingIcon : icon,
                key: ValueKey(isActive),
                color: isActive ? color : color.withOpacity(0.7),
                size: 36,
              ),
            ),
            const SizedBox(height: 12),
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 180),
              style: TextStyle(
                color: isActive ? color : color.withOpacity(0.7),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
              child: Text(isActive ? "Envoi…" : label),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool ready = _targetDeviceAddress != null && _pairingIdentifier != null;

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [

            // ── Header ──────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
              child: Row(
                children: [
                  RichText(
                    text: const TextSpan(
                      children: [
                        TextSpan(
                          text: "Aegis",
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.5,
                          ),
                        ),
                        TextSpan(
                          text: "Lock",
                          style: TextStyle(
                            color: _accent,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (_isLocking)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: _accent.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _accent.withOpacity(0.3)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 10, height: 10,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: _accent,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text("Envoi",
                              style: TextStyle(
                                  color: _accent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500)),
                        ],
                      ),
                    ),
                ],
              ),
            ),

            // ── Body ─────────────────────────────────────────────────
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [

                    const Spacer(),

                    _buildDeviceCard(),

                    const SizedBox(height: 20),

                    // ── Action area ───────────────────────────────
                    if (!ready)
                      _buildEmptyState()
                    else
                      _buildActionButtons(),

                    // ── Error chip ────────────────────────────────
                    if (_lastError != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                        decoration: BoxDecoration(
                          color: Colors.red.withOpacity(0.06),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.red.withOpacity(0.15)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.error_outline,
                                color: Colors.redAccent, size: 13),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _lastError!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.redAccent, fontSize: 12),
                              ),
                            ),
                            GestureDetector(
                              onTap: () => setState(() => _lastError = null),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(Icons.close,
                                    color: Colors.redAccent.withOpacity(0.45),
                                    size: 13),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 32),
                  ],
                ),
              ),
            ),

            // ── History ──────────────────────────────────────────────
            if (_events.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "RÉCENT",
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.2),
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ...(_events.take(3).map((e) => Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                Icon(e.icon, size: 13, color: e.color),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Text(e.label,
                                      style: TextStyle(
                                          color: Colors.white.withOpacity(0.5),
                                          fontSize: 12)),
                                ),
                                Text(
                                  "il y a ${e.relativeTime}",
                                  style: TextStyle(
                                      color: Colors.white.withOpacity(0.18),
                                      fontSize: 11),
                                ),
                              ],
                            ),
                          ))),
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
