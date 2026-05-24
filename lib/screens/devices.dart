import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String aegisScanUuid       = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7"; // advertised UUID for BLE scan filter
const String aegisGattServiceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe8"; // actual GATT service
const String aegisGattCharUuid    = "bf27730d-860a-4e09-889c-2d8b6a9e0fe1"; // actual GATT characteristic

class DevicesPage extends StatefulWidget {
  final bool isVisible;
  const DevicesPage({super.key, this.isVisible = false});
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage>
    with SingleTickerProviderStateMixin {

  final Map<String, ScanResult> _foundDevices = {};
  String? _selectedDeviceId;
  String? _connectingDeviceId;
  bool    _isScanning = false;
  int     _scanSecondsLeft = 0;

  StreamSubscription<List<ScanResult>>? _scanSub;
  Timer? _scanTimer;
  Timer? _countdownTimer;

  late AnimationController _pulseCtrl;
  late Animation<double>   _ring1;
  late Animation<double>   _ring2;

  static const Color _accent = Color(0xFF4067D0);
  static const Color _bg     = Color(0xFF0B0D12);
  static const Color _card   = Color(0xFF111520);
  static const int   _scanDurationSec = 30;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
    _ring1 = CurvedAnimation(
      parent: _pulseCtrl,
      curve: const Interval(0.0, 0.85, curve: Curves.easeOut),
    );
    _ring2 = CurvedAnimation(
      parent: _pulseCtrl,
      curve: const Interval(0.38, 1.0, curve: Curves.easeOut),
    );
    _loadData();
  }

  @override
  void didUpdateWidget(DevicesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isVisible && !oldWidget.isVisible) {
      _foundDevices.clear();
      _startScan();
    } else if (!widget.isVisible && oldWidget.isVisible) {
      _stopScan();
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _scanSub?.cancel();
    _scanTimer?.cancel();
    _countdownTimer?.cancel();
    FlutterBluePlus.stopScan();
    super.dispose();
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => _selectedDeviceId = prefs.getString('target_device_id'));
  }

  void _startScan() {
    setState(() {
      _isScanning = true;
      _scanSecondsLeft = _scanDurationSec;
    });
    _doScan();
  }

  void _restartScan() {
    if (!mounted) return;
    setState(() {
      _isScanning = true;
      _scanSecondsLeft = _scanDurationSec;
    });
    _doScan();
  }

  void _doScan() {
    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      setState(() {
        for (final r in results) {
          if (r.advertisementData.serviceUuids.contains(Guid(aegisScanUuid))) {
            _foundDevices[r.device.remoteId.str] = r;
          }
        }
      });
    });

    FlutterBluePlus.startScan();

    _scanTimer?.cancel();
    _scanTimer = Timer(const Duration(seconds: _scanDurationSec), () {
      if (mounted && widget.isVisible) {
        _restartScan();
      } else {
        _stopScan();
      }
    });

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _scanSecondsLeft--);
    });
  }

  void _stopScan() {
    FlutterBluePlus.stopScan();
    _scanSub?.cancel();
    _scanSub = null;
    _scanTimer?.cancel();
    _countdownTimer?.cancel();
    if (mounted) setState(() { _isScanning = false; _scanSecondsLeft = 0; });
  }

  Future<void> _connectAndSelect(ScanResult scanResult) async {
    final device = scanResult.device;
    if (_connectingDeviceId != null) return;
    setState(() => _connectingDeviceId = device.remoteId.str);
    _stopScan();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('target_device_id', device.remoteId.str);
    final name = device.platformName.isNotEmpty ? device.platformName : 'PC-AEGIS';
    await prefs.setString('target_device_name', name);
    setState(() => _selectedDeviceId = device.remoteId.str);

    if (!mounted) return;

    if (mounted) {
      _showSnack("Cible enregistrée", _accent.withAlpha(220),
          duration: const Duration(seconds: 2));
    }
    if (mounted) setState(() => _connectingDeviceId = null);
  }

  void _showSnack(String msg, Color bg, {Duration duration = const Duration(seconds: 3)}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 13)),
      backgroundColor: bg,
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 100),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      duration: duration,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final devices = _foundDevices.values.toList();

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [

            // ── Header ─────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 20, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "Sonar",
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 22,
                          letterSpacing: -0.4,
                        ),
                      ),
                      const SizedBox(height: 3),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 300),
                        child: Text(
                          key: ValueKey('${_isScanning}_${_foundDevices.length}'),
                          _isScanning
                              ? (_foundDevices.isEmpty
                                  ? "Écoute en cours…"
                                  : "${_foundDevices.length} appareil${_foundDevices.length > 1 ? 's' : ''} trouvé${_foundDevices.length > 1 ? 's' : ''}")
                              : "En attente",
                          style: TextStyle(
                            color: _isScanning && _foundDevices.isNotEmpty
                                ? _accent.withOpacity(0.7)
                                : Colors.white.withOpacity(0.25),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  _StatusPill(isScanning: _isScanning, secondsLeft: _scanSecondsLeft),
                ],
              ),
            ),

            const SizedBox(height: 28),

            // ── Radar ───────────────────────────────────────────────
            Center(
              child: SizedBox(
                width: 160, height: 160,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Sonar rings
                    if (_isScanning) ...[
                      AnimatedBuilder(
                        animation: _ring1,
                        builder: (_, __) => _SonarRing(progress: _ring1.value),
                      ),
                      AnimatedBuilder(
                        animation: _ring2,
                        builder: (_, __) => _SonarRing(progress: _ring2.value),
                      ),
                    ],
                    // Inner circle
                    Container(
                      width: 82, height: 82,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isScanning
                            ? _accent.withOpacity(0.06)
                            : Colors.white.withOpacity(0.03),
                        border: Border.all(
                          color: _isScanning
                              ? _accent.withOpacity(0.28)
                              : Colors.white.withOpacity(0.07),
                          width: 1,
                        ),
                      ),
                      child: Icon(
                        Icons.bluetooth_searching,
                        color: _isScanning ? _accent : Colors.white.withOpacity(0.14),
                        size: 32,
                      ),
                    ),
                    // Count badge
                    if (_foundDevices.isNotEmpty)
                      Positioned(
                        top: 18, right: 18,
                        child: Container(
                          width: 20, height: 20,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: _accent,
                          ),
                          child: Center(
                            child: Text(
                              '${_foundDevices.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),
            Divider(height: 1, color: Colors.white.withOpacity(0.06)),

            // ── Device list ─────────────────────────────────────────
            Expanded(
              child: devices.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.only(top: 20),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Text(
                          _isScanning ? "Aucun appareil Aegis trouvé" : "—",
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.12),
                            fontSize: 12,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                      itemCount: devices.length,
                      itemBuilder: (context, i) {
                        final r = devices[i];
                        final d = r.device;
                        return _DeviceTile(
                          name: d.platformName.isEmpty ? 'PC-AEGIS' : d.platformName,
                          address: d.remoteId.str,
                          rssi: r.rssi,
                          isSelected: _selectedDeviceId == d.remoteId.str,
                          isConnecting: _connectingDeviceId == d.remoteId.str,
                          onTap: _connectingDeviceId != null
                              ? null
                              : () => _connectAndSelect(r),
                        );
                      },
                    ),
            ),

            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

// ── Sonar ring ─────────────────────────────────────────────────────────────

class _SonarRing extends StatelessWidget {
  final double progress; // 0.0 → 1.0
  const _SonarRing({required this.progress});

  static const Color _accent = Color(0xFF4067D0);

  @override
  Widget build(BuildContext context) {
    final size = 82.0 + (78.0 * progress);
    return Center(
      child: Opacity(
        opacity: ((1 - progress) * 0.28).clamp(0.0, 1.0),
        child: Container(
          width: size, height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: _accent, width: 1.0),
          ),
        ),
      ),
    );
  }
}

// ── Status pill ────────────────────────────────────────────────────────────

class _StatusPill extends StatelessWidget {
  final bool isScanning;
  final int secondsLeft;
  const _StatusPill({required this.isScanning, required this.secondsLeft});

  static const Color _accent = Color(0xFF4067D0);

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: isScanning ? _accent.withOpacity(0.07) : Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isScanning
              ? _accent.withOpacity(0.22)
              : Colors.white.withOpacity(0.08),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 400),
            width: 5, height: 5,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isScanning ? _accent : Colors.white.withOpacity(0.2),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            isScanning ? "${secondsLeft}s" : "—",
            style: TextStyle(
              color: isScanning
                  ? _accent.withOpacity(0.85)
                  : Colors.white.withOpacity(0.25),
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Device tile ────────────────────────────────────────────────────────────

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.name,
    required this.address,
    required this.rssi,
    required this.isSelected,
    required this.isConnecting,
    required this.onTap,
  });

  final String name;
  final String address;
  final int rssi;
  final bool isSelected;
  final bool isConnecting;
  final VoidCallback? onTap;

  static const Color _accent = Color(0xFF4067D0);

  Color _rssiColor() {
    if (rssi >= -60) return _accent;
    if (rssi >= -75) return Colors.orange;
    return Colors.redAccent;
  }

  int _rssiStrength() {
    if (rssi >= -55) return 4;
    if (rssi >= -65) return 3;
    if (rssi >= -75) return 2;
    if (rssi >= -85) return 1;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final color = _rssiColor();
    final strength = _rssiStrength();

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          splashColor: _accent.withOpacity(0.06),
          highlightColor: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            decoration: BoxDecoration(
              color: isSelected
                  ? _accent.withOpacity(0.07)
                  : Colors.white.withOpacity(0.03),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isSelected
                    ? _accent.withOpacity(0.25)
                    : Colors.white.withOpacity(0.06),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.computer,
                  size: 16,
                  color: isSelected ? _accent : Colors.white.withOpacity(0.22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isSelected ? Colors.white : Colors.white.withOpacity(0.8),
                          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        address,
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.18),
                          fontFamily: 'monospace',
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (isConnecting)
                  const SizedBox(
                    width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 1.5, color: _accent),
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: List.generate(4, (i) {
                          final h = 4.0 + i * 3.0;
                          return Container(
                            width: 3, height: h,
                            margin: const EdgeInsets.only(left: 2),
                            decoration: BoxDecoration(
                              color: i < strength ? color : Colors.white.withOpacity(0.07),
                              borderRadius: BorderRadius.circular(1),
                            ),
                          );
                        }),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        "$rssi",
                        style: TextStyle(
                          color: color,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
