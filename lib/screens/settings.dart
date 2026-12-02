import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:local_auth/local_auth.dart';

import '../background_lock_service.dart';
import '../security_service.dart';
import '../rssi_distance.dart';
import 'pairing.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with SingleTickerProviderStateMixin {
  final TextEditingController _nameController = TextEditingController();

  String  _desktopPayloadMode = 'id_pin';
  bool    _saved              = false;
  bool?   _batteryOptDisabled;
  bool    _showQrHint         = false;

  late final AnimationController _pulseCtrl;
  late final Animation<double>   _pulseAnim;

  // Auto-lock
  // _threshold reste le seuil RSSI (dBm) envoyé au service natif ; l'UI le règle
  // en mètres via RssiDistance pour rester intuitif.
  bool    _autoLockEnabled   = false;
  double  _threshold         = -65;
  bool    _autoUnlockEnabled = false;

  // Délai de grâce (secondes) avant que le desktop verrouille une fois hors de portée.
  // Transmis au desktop dans le beacon de présence (cf. DESKTOP_INTERACTIONS.md §Phase 3).
  int     _delaySec          = 10;

  // Bornes de distance du slider (mètres).
  static const double _minDistance = 1.0;
  static const double _maxDistance = 15.0;

  // Bornes du délai de verrouillage (secondes).
  static const double _minDelay = 0.0;
  static const double _maxDelay = 60.0;

  // Pairing state
  String? _targetDeviceName;
  String? _targetDeviceAddress;
  String? _pairingIdentifier;

  static const Color _accent  = Color(0xFF4F7EFF);
  static const Color _bg      = Color(0xFF0B0D14);
  static const Color _border  = Color(0xFF1C2035);

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..repeat(reverse: true);
    _pulseAnim = CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut);
    _loadPrefs();
    _refreshBatteryStatus();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _nameController.text    = prefs.getString('display_name') ?? "AegisPhone-PRIME";
      _desktopPayloadMode     = prefs.getString('desktop_payload_mode') ?? 'id_pin';
      _autoLockEnabled        = prefs.getBool('auto_lock_enabled') ?? false;
      final rawThreshold = prefs.get('auto_lock_threshold');
      _threshold = rawThreshold != null ? (rawThreshold as num).toDouble() : -65.0;
      final rawDelay = prefs.get('auto_lock_delay');
      _delaySec = rawDelay != null ? (rawDelay as num).toInt() : 10;
      _autoUnlockEnabled      = prefs.getBool('auto_unlock_enabled') ?? false;
      _targetDeviceName       = prefs.getString('target_device_name');
      _targetDeviceAddress    = prefs.getString('target_device_id');
      _pairingIdentifier      = prefs.getString('pairing_identifier');
      final qrHintDone        = prefs.getBool('qr_hint_done') ?? false;
      _showQrHint             = !qrHintDone && _pairingIdentifier == null;
    });
  }

  Future<void> _refreshBatteryStatus() async {
    final ok = await BackgroundLockService.isBatteryOptimizationDisabled();
    if (mounted) setState(() => _batteryOptDisabled = ok);
  }

  Future<void> _saveDisplayName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('display_name', name);
    if (mounted) {
      setState(() => _saved = true);
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) setState(() => _saved = false);
      });
    }
  }

  Future<void> _savePayloadMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('desktop_payload_mode', mode);
    if (mounted) setState(() => _desktopPayloadMode = mode);
  }

  Future<void> _setAutoLock(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_lock_enabled', enabled);
    setState(() => _autoLockEnabled = enabled);
    if (enabled) {
      await _syncService(prefs);
    } else {
      await BackgroundLockService.stop();
      await prefs.setBool('auto_unlock_enabled', false);
      setState(() => _autoUnlockEnabled = false);
    }
  }

  // value = distance en mètres → convertie en seuil RSSI pour le service natif.
  Future<void> _setThreshold(double meters) async {
    final prefs = await SharedPreferences.getInstance();
    final rssi  = RssiDistance.rssiForDistance(meters);
    await prefs.setInt('auto_lock_threshold', rssi);
    setState(() => _threshold = rssi.toDouble());
    if (_autoLockEnabled) await _syncService(prefs);
  }

  // Délai de grâce (secondes) avant verrouillage côté desktop.
  Future<void> _setDelay(double seconds) async {
    final prefs = await SharedPreferences.getInstance();
    final s = seconds.round();
    await prefs.setInt('auto_lock_delay', s);
    setState(() => _delaySec = s);
    if (_autoLockEnabled) await _syncService(prefs);
  }

  Future<void> _setAutoUnlock(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_unlock_enabled', enabled);
    setState(() => _autoUnlockEnabled = enabled);
    if (_autoLockEnabled) await _syncService(prefs);
  }

  Future<void> _syncService(SharedPreferences prefs) async {
    final addr = prefs.getString('target_device_id') ?? _targetDeviceAddress;
    final id   = prefs.getString('pairing_identifier') ?? _pairingIdentifier;
    if (addr == null || id == null) return;
    await BackgroundLockService.start(
      targetAddress: addr,
      identifier: id,
      threshold: _threshold.round(),
      delay: _delaySec,
      autoUnlock: _autoUnlockEnabled,
    );
  }

  Future<void> _openPairing() async {
    if (!mounted) return;

    // Biométrie requise avant d'ouvrir l'écran d'appairage
    try {
      final auth = LocalAuthentication();
      final ok = await auth.authenticate(
        localizedReason: "Confirmez votre identité pour lancer l'appairage",
        persistAcrossBackgrounding: true,
        biometricOnly: false,
      );
      if (!ok || !mounted) return;
    } catch (_) {
      return;
    }

    if (_showQrHint) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('qr_hint_done', true);
      if (mounted) setState(() => _showQrHint = false);
    }
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const Pairing()),
    );
    await _loadPrefs();
  }

  Future<void> _resetPairing() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF161920),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: _border),
        ),
        title: const Text(
          "Réinitialiser l'appairage ?",
          style: TextStyle(color: Colors.white, fontSize: 15),
        ),
        content: Text(
          "Les identifiants d'appairage seront effacés. Vous devrez rescanner le QR code du PC.",
          style: TextStyle(color: Colors.white.withOpacity(0.5), fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text("Annuler",
                style: TextStyle(color: Colors.white.withOpacity(0.4))),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text("Réinitialiser",
                style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pairing_identifier');
    await prefs.remove('pairing_secret');
    await prefs.remove('protocol_version');
    if (_autoLockEnabled) {
      // Le service envoie « ping|off » au PC puis efface lui-même la psk.
      await BackgroundLockService.stop(clearPsk: true);
    } else {
      try { await SecurityService.clearPsk(); } catch (_) {}
    }
    await prefs.setBool('auto_lock_enabled', false);
    await prefs.setBool('auto_unlock_enabled', false);
    await _loadPrefs();
  }

  @override
  Widget build(BuildContext context) {
    final bool paired = _pairingIdentifier != null;

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 24),

              // ── Header ──────────────────────────────────────────
              Row(
                children: [
                  Container(
                    width: 38, height: 38,
                    decoration: BoxDecoration(
                      color: _accent.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _accent.withOpacity(0.25)),
                    ),
                    child: const Icon(Icons.tune, color: _accent, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "Config",
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 17,
                        ),
                      ),
                      Text(
                        "Paramètres système",
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.35),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 36),

              // ── Section: Appairage ───────────────────────────────
              _SectionLabel(label: "Appairage"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 34, height: 34,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: paired
                                ? _accent.withOpacity(0.1)
                                : Colors.orange.withOpacity(0.1),
                            border: Border.all(
                              color: paired
                                  ? _accent.withOpacity(0.3)
                                  : Colors.orange.withOpacity(0.3),
                            ),
                          ),
                          child: Icon(
                            paired ? Icons.computer_outlined : Icons.computer_outlined,
                            size: 16,
                            color: paired ? _accent : Colors.orange,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _targetDeviceName?.isNotEmpty == true
                                    ? _targetDeviceName!
                                    : "Aucun PC sélectionné",
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                paired
                                    ? "Appairé — id: $_pairingIdentifier"
                                    : "Non appairé",
                                style: TextStyle(
                                  color: paired
                                      ? _accent.withOpacity(0.6)
                                      : Colors.orange.withOpacity(0.6),
                                  fontSize: 11,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        Container(
                          width: 8, height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: paired
                                ? _accent.withOpacity(0.7)
                                : Colors.orange.withOpacity(0.6),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: _openPairing,
                            child: _showQrHint
                                ? AnimatedBuilder(
                                    animation: _pulseAnim,
                                    builder: (_, __) => Transform.scale(
                                      scale: 1.0 + _pulseAnim.value * 0.08,
                                      child: Container(
                                      height: 42,
                                      decoration: BoxDecoration(
                                        color: _accent.withOpacity(
                                            0.06 + _pulseAnim.value * 0.14),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: _accent.withOpacity(
                                              0.25 + _pulseAnim.value * 0.55),
                                          width: 1.5,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(Icons.qr_code_scanner,
                                              color: _accent, size: 16),
                                          const SizedBox(width: 8),
                                          Text(
                                            paired
                                                ? "Ré-appairer"
                                                : "Appairer le PC",
                                            style: TextStyle(
                                              color: _accent,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),   // Transform.scale
                                )      // AnimatedBuilder
                                : Container(
                                    height: 42,
                                    decoration: BoxDecoration(
                                      color: _accent.withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: _accent.withOpacity(0.3)),
                                    ),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(Icons.qr_code_scanner,
                                            color: _accent, size: 16),
                                        const SizedBox(width: 8),
                                        Text(
                                          paired
                                              ? "Ré-appairer"
                                              : "Appairer le PC",
                                          style: TextStyle(
                                            color: _accent,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                          ),
                        ),
                        if (paired) ...[
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: _resetPairing,
                            child: Container(
                              width: 42, height: 42,
                              decoration: BoxDecoration(
                                color: Colors.red.withOpacity(0.07),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                    color: Colors.red.withOpacity(0.2)),
                              ),
                              child: const Icon(Icons.link_off,
                                  color: Colors.redAccent, size: 16),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // ── Section: Auto-verrou ─────────────────────────────
              _SectionLabel(label: "Verrou automatique"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  children: [
                    // Auto-lock toggle
                    Row(
                      children: [
                        Icon(Icons.sensors,
                            color: _autoLockEnabled
                                ? _accent
                                : Colors.white30,
                            size: 18),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                "Verrou automatique",
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                "Verrouille le PC quand le téléphone s'éloigne",
                                style: TextStyle(
                                  color: Colors.white.withOpacity(0.3),
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _MinSwitch(
                          value: _autoLockEnabled,
                          onChanged: (!paired || _targetDeviceAddress == null)
                              ? null
                              : _setAutoLock,
                          color: _accent,
                        ),
                      ],
                    ),

                    if (!paired || _targetDeviceAddress == null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withOpacity(0.06),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.redAccent.withOpacity(0.2)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.warning_amber_outlined,
                                color: Colors.redAccent.withOpacity(0.6), size: 13),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                "Appairez un PC dans Config d'abord.",
                                style: TextStyle(
                                  color: Colors.redAccent.withOpacity(0.7),
                                  fontSize: 11,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    if (_autoLockEnabled) ...[
                      const SizedBox(height: 16),
                      const Divider(color: Color(0xFF232840), height: 1),
                      const SizedBox(height: 16),

                      // Distance slider — verrouille au-delà de cette distance
                      Builder(builder: (context) {
                        final distance = RssiDistance.fromRssi(_threshold.round())
                            .clamp(_minDistance, _maxDistance);
                        return Column(
                          children: [
                            Row(
                              children: [
                                Text(
                                  "Distance de verrouillage",
                                  style: TextStyle(
                                    color: Colors.white.withOpacity(0.55),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const Spacer(),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: _accent.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                        color: _accent.withOpacity(0.25)),
                                  ),
                                  child: Text(
                                    "~${distance.toStringAsFixed(1)} m",
                                    style: TextStyle(
                                      color: _accent,
                                      fontSize: 12,
                                      fontFamily: 'monospace',
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: _accent,
                                inactiveTrackColor: _border,
                                thumbColor: _accent,
                                overlayColor: _accent.withOpacity(0.1),
                                trackHeight: 3,
                                thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 8),
                              ),
                              child: Slider(
                                value: distance,
                                min: _minDistance,
                                max: _maxDistance,
                                divisions: 28,
                                onChanged: _setThreshold,
                              ),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text("${_minDistance.toStringAsFixed(0)} m",
                                    style: TextStyle(
                                        color: Colors.white.withOpacity(0.2),
                                        fontSize: 10)),
                                Text("proche       loin",
                                    style: TextStyle(
                                        color: Colors.white.withOpacity(0.2),
                                        fontSize: 10)),
                                Text("${_maxDistance.toStringAsFixed(0)} m",
                                    style: TextStyle(
                                        color: Colors.white.withOpacity(0.2),
                                        fontSize: 10)),
                              ],
                            ),
                          ],
                        );
                      }),

                      const SizedBox(height: 14),

                      // Délai de grâce avant verrouillage (transmis au desktop)
                      Column(
                        children: [
                          Row(
                            children: [
                              Text(
                                "Délai avant verrouillage",
                                style: TextStyle(
                                  color: Colors.white.withOpacity(0.55),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: _accent.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: _accent.withOpacity(0.25)),
                                ),
                                child: Text(
                                  _delaySec == 0 ? "immédiat" : "${_delaySec}s",
                                  style: TextStyle(
                                    color: _accent,
                                    fontSize: 12,
                                    fontFamily: 'monospace',
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              activeTrackColor: _accent,
                              inactiveTrackColor: _border,
                              thumbColor: _accent,
                              overlayColor: _accent.withOpacity(0.1),
                              trackHeight: 3,
                              thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 8),
                            ),
                            child: Slider(
                              value: _delaySec.toDouble()
                                  .clamp(_minDelay, _maxDelay),
                              min: _minDelay,
                              max: _maxDelay,
                              divisions: 12,
                              onChanged: _setDelay,
                            ),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text("0 s",
                                  style: TextStyle(
                                      color: Colors.white.withOpacity(0.2),
                                      fontSize: 10)),
                              Text("${_maxDelay.toStringAsFixed(0)} s",
                                  style: TextStyle(
                                      color: Colors.white.withOpacity(0.2),
                                      fontSize: 10)),
                            ],
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),
                      const Divider(color: Color(0xFF232840), height: 1),
                      const SizedBox(height: 16),

                      // Auto-unlock toggle
                      Row(
                        children: [
                          Icon(Icons.lock_open_outlined,
                              color: _autoUnlockEnabled
                                  ? Colors.redAccent
                                  : Colors.white30,
                              size: 18),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  "Déverrouiller à l'ouverture",
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  "Déverrouille le PC à chaque ouverture du téléphone",
                                  style: TextStyle(
                                    color: Colors.white.withOpacity(0.3),
                                    fontSize: 11,
                                    height: 1.3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _MinSwitch(
                            value: _autoUnlockEnabled,
                            onChanged: _setAutoUnlock,
                            color: Colors.redAccent,
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // ── Section: Identity ────────────────────────────────
              _SectionLabel(label: "Identité"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Nom d'affichage",
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.45),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _nameController,
                            onSubmitted: _saveDisplayName,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 14),
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: Colors.black.withOpacity(0.3),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 12),
                              hintText: "AegisPhone-...",
                              hintStyle: TextStyle(
                                  color: Colors.white.withOpacity(0.2)),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: _border),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(
                                    color: _accent.withOpacity(0.6)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        GestureDetector(
                          onTap: () =>
                              _saveDisplayName(_nameController.text),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 300),
                            width: 44, height: 44,
                            decoration: BoxDecoration(
                              color: _saved
                                  ? _accent.withOpacity(0.15)
                                  : _accent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              _saved
                                  ? Icons.check
                                  : Icons.save_outlined,
                              color: _saved ? _accent : Colors.white,
                              size: 20,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_saved) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Icon(Icons.check_circle_outline,
                              color: _accent, size: 13),
                          const SizedBox(width: 6),
                          Text(
                            "Sauvegardé",
                            style: TextStyle(color: _accent, fontSize: 11),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // ── Section: Protocol ────────────────────────────────
              _SectionLabel(label: "Protocole"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Format payload chiffré",
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.45),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 14),
                    ...[
                      _PayloadOption(
                        value: 'id_pin',
                        label: 'identifier:pin',
                        description: 'Recommandé — desktop attend ce format',
                        groupValue: _desktopPayloadMode,
                        onChanged: _savePayloadMode,
                      ),
                      const SizedBox(height: 10),
                      _PayloadOption(
                        value: 'command',
                        label: 'lock / unlock',
                        description: 'Commande seule sans identifiant',
                        groupValue: _desktopPayloadMode,
                        onChanged: _savePayloadMode,
                      ),
                      const SizedBox(height: 10),
                      _PayloadOption(
                        value: 'id_pin_command',
                        label: 'identifier:pin:command',
                        description: 'Mode debug — format étendu',
                        groupValue: _desktopPayloadMode,
                        onChanged: _savePayloadMode,
                      ),
                    ],
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.25),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline,
                              color: Colors.white.withOpacity(0.25),
                              size: 14),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              "Le payload est chiffré en AES-256-GCM avant d'être diffusé dans manufacturerData.",
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.3),
                                fontSize: 11,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // ── Section: Background ──────────────────────────────
              _SectionLabel(label: "Arrière-plan"),
              const SizedBox(height: 12),
              _Card(
                child: Row(
                  children: [
                    Icon(
                      _batteryOptDisabled == true
                          ? Icons.battery_charging_full_outlined
                          : Icons.battery_alert_outlined,
                      color: _batteryOptDisabled == true
                          ? _accent
                          : Colors.orange,
                      size: 18,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            "Optimisation batterie",
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _batteryOptDisabled == null
                                ? "Vérification…"
                                : _batteryOptDisabled!
                                    ? "Désactivée — service stable écran éteint"
                                    : "Active — peut interrompre le service BLE",
                            style: TextStyle(
                              color: _batteryOptDisabled == true
                                  ? _accent.withOpacity(0.7)
                                  : Colors.orange.withOpacity(0.8),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_batteryOptDisabled == false)
                      GestureDetector(
                        onTap: () async {
                          await BackgroundLockService
                              .requestDisableBatteryOptimization();
                          await Future.delayed(
                              const Duration(milliseconds: 800));
                          await _refreshBatteryStatus();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.orange.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: Colors.orange.withOpacity(0.3)),
                          ),
                          child: const Text(
                            "Corriger",
                            style: TextStyle(
                              color: Colors.orange,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      )
                    else if (_batteryOptDisabled == true)
                      Icon(Icons.check_circle_outline,
                          color: _accent, size: 18),
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // ── Section: About ───────────────────────────────────
              _SectionLabel(label: "Système"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  children: [
                    _InfoRow(label: "Protocole",   value: "BLE 5.0 + ECIES/AES-GCM"),
                    const SizedBox(height: 12),
                    _InfoRow(label: "Phase 0",     value: "GATT — appairage PIN"),
                    const SizedBox(height: 12),
                    _InfoRow(label: "Phase 1",     value: "GATT — échange ECDH P-256"),
                    const SizedBox(height: 12),
                    _InfoRow(label: "Phase 2",     value: "Advertisement — commandes"),
                  ],
                ),
              ),

              const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Reusable widgets ───────────────────────────────────────────────────────

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: Colors.white.withOpacity(0.28),
            fontSize: 10,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.5,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Container(height: 1, color: const Color(0xFF232840)),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF161920),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF232840)),
      ),
      child: child,
    );
  }
}

class _PayloadOption extends StatelessWidget {
  const _PayloadOption({
    required this.value,
    required this.label,
    required this.description,
    required this.groupValue,
    required this.onChanged,
  });

  final String value;
  final String label;
  final String description;
  final String groupValue;
  final ValueChanged<String> onChanged;

  static const Color _accent = Color(0xFF4067D0);

  @override
  Widget build(BuildContext context) {
    final selected = value == groupValue;
    return GestureDetector(
      onTap: () => onChanged(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? _accent : const Color(0xFF1C2035),
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 16, height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.transparent,
                border: Border.all(
                    color: selected ? _accent : Colors.white24, width: 1.5),
              ),
              child: selected
                  ? Center(
                      child: Container(
                        width: 7, height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _accent,
                        ),
                      ),
                    )
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: selected ? _accent : Colors.white,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  Text(
                    description,
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.3),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withOpacity(0.3),
            fontSize: 12,
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white60,
            fontFamily: 'monospace',
            fontSize: 11,
          ),
        ),
      ],
    );
  }
}

// Switch minimaliste : contour coloré + rond coloré, fond transparent
class _MinSwitch extends StatelessWidget {
  const _MinSwitch({
    required this.value,
    required this.onChanged,
    required this.color,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Switch(
      value: value,
      onChanged: onChanged,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return Colors.white12;
        return states.contains(WidgetState.selected)
            ? color
            : Colors.white38;
      }),
      trackColor: WidgetStateProperty.all(Colors.transparent),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return Colors.white12;
        return states.contains(WidgetState.selected)
            ? color
            : Colors.white.withOpacity(0.15);
      }),
    );
  }
}
