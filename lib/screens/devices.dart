import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'pairing.dart';

const String aegisServiceUuid      = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const String aegisPhase0ServiceUuid = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7";
const String aegisPhase0CharUuid    = "bf27730d-860a-4e09-889c-2d8b6a9e0fe0";
const String aegisGattServiceUuid  = "bf27730d-860a-4e09-889c-2d8b6a9e0fe8";
const String aegisGattCharUuid     = "bf27730d-860a-4e09-889c-2d8b6a9e0fe1";

class DevicesPage extends StatefulWidget {
  const DevicesPage({super.key});
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> with SingleTickerProviderStateMixin {
  final Map<String, ScanResult> _foundDevices = {};
  String? _selectedDeviceId;
  bool _isScanning = false;
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  static const Color _cyan   = Color(0xFF64FFDA);
  static const Color _bg     = Color(0xFF0F1115);
  static const Color _card   = Color(0xFF161920);
  static const Color _border = Color(0xFF1E2530);

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 2))
      ..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.3, end: 1.0).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );
    _loadData();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() => _selectedDeviceId = prefs.getString('target_device_id'));
  }

  void _toggleScan() async {
    if (_isScanning) {
      await FlutterBluePlus.stopScan();
      if (mounted) setState(() => _isScanning = false);
    } else {
      setState(() {
        _isScanning = true;
        _foundDevices.clear();
      });
      FlutterBluePlus.scanResults.listen((results) {
        if (mounted) {
          setState(() {
            for (var r in results) {
              if (r.advertisementData.serviceUuids.contains(Guid(aegisServiceUuid))) {
                _foundDevices[r.device.remoteId.str] = r;
              }
            }
          });
        }
      });
      await FlutterBluePlus.startScan();
    }
  }

  Future<void> _connectAndSelect(BluetoothDevice device) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('target_device_id', device.remoteId.str);
    setState(() => _selectedDeviceId = device.remoteId.str);

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text("VÉRIFICATION GATT EN COURS...",
            style: TextStyle(fontFamily: 'monospace')),
        backgroundColor: Colors.orange.shade800,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );

    try {
      await device.connect(autoConnect: false).timeout(const Duration(seconds: 5));
      List<BluetoothService> services = await device.discoverServices();

      bool phase0Found = false;
      bool phase1Found = false;
      final List<String> inventory = [];

      for (var s in services) {
        inventory.add('service ${s.uuid}');
        for (var c in s.characteristics) {
          inventory.add('  char ${c.uuid}');
        }
        final sUuid = s.uuid.toString().toLowerCase();
        if (sUuid == aegisPhase0ServiceUuid.toLowerCase()) {
          for (var c in s.characteristics) {
            if (c.uuid.toString().toLowerCase() == aegisPhase0CharUuid.toLowerCase()) {
              phase0Found = true;
            }
          }
        }
        if (sUuid == aegisGattServiceUuid.toLowerCase()) {
          for (var c in s.characteristics) {
            if (c.uuid.toString().toLowerCase() == aegisGattCharUuid.toLowerCase()) {
              phase1Found = true;
            }
          }
        }
      }

      // ignore: avoid_print
      print('[AEGIS][GATT] ${device.remoteId.str} discovered:\n${inventory.join('\n')}');

      if (mounted) {
        if (phase0Found) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                phase1Found
                    ? "CIBLE ENREGISTRÉE\nPhase 0 ✓  Phase 1 (ECIES) ✓"
                    : "CIBLE ENREGISTRÉE\nPhase 0 ✓  Phase 1 en attente d'appairage",
                style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold),
              ),
              backgroundColor: _cyan.withOpacity(0.85),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          );
        } else {
          final hint = inventory.isEmpty
              ? 'Aucun service remonté — AegisLock desktop est-il lancé ?'
              : 'Services vus :\n${inventory.take(12).join('\n')}';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                "SERVICE D'APPAIRAGE INTROUVABLE\n"
                "Attendu : $aegisPhase0ServiceUuid\n\n$hint",
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
              backgroundColor: Colors.redAccent.shade700,
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              duration: const Duration(seconds: 8),
            ),
          );
        }
      }
      await device.disconnect();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("ÉCHEC : $e",
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
            backgroundColor: Colors.redAccent.shade700,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    }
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
            // ── Header ──────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
              child: Row(
                children: [
                  Container(
                    width: 38, height: 38,
                    decoration: BoxDecoration(
                      color: _cyan.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _cyan.withOpacity(0.3)),
                    ),
                    child: const Icon(Icons.track_changes, color: _cyan, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text("SONAR",
                          style: TextStyle(
                              color: Colors.white,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              letterSpacing: 4)),
                      Text("DÉTECTION BLE",
                          style: TextStyle(
                              color: Colors.white.withOpacity(0.35),
                              fontFamily: 'monospace',
                              fontSize: 10,
                              letterSpacing: 2)),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            // ── Radar visual ────────────────────────────────────────
            Center(
              child: SizedBox(
                width: 140,
                height: 140,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Outer ring
                    AnimatedBuilder(
                      animation: _pulseAnim,
                      builder: (_, __) => Opacity(
                        opacity: _isScanning ? _pulseAnim.value * 0.25 : 0.07,
                        child: Container(
                          width: 140, height: 140,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: _cyan, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                    // Mid ring
                    AnimatedBuilder(
                      animation: _pulseAnim,
                      builder: (_, __) => Opacity(
                        opacity: _isScanning ? _pulseAnim.value * 0.4 : 0.12,
                        child: Container(
                          width: 100, height: 100,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: _cyan, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                    // Inner circle
                    Container(
                      width: 60, height: 60,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isScanning ? _cyan.withOpacity(0.15) : Colors.white.withOpacity(0.04),
                        border: Border.all(
                            color: _isScanning ? _cyan.withOpacity(0.6) : Colors.white.withOpacity(0.1),
                            width: 1.5),
                      ),
                      child: Icon(Icons.track_changes,
                          color: _isScanning ? _cyan : Colors.white24, size: 28),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 24),

            // ── Scan button ─────────────────────────────────────────
            Center(
              child: GestureDetector(
                onTap: _toggleScan,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 12),
                  decoration: BoxDecoration(
                    color: _isScanning ? Colors.white.withOpacity(0.06) : _cyan,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                        color: _isScanning ? _cyan.withOpacity(0.4) : _cyan,
                        width: 1.5),
                    boxShadow: _isScanning
                        ? []
                        : [BoxShadow(color: _cyan.withOpacity(0.25), blurRadius: 16, spreadRadius: 2)],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _isScanning ? Icons.stop_circle_outlined : Icons.radar,
                        color: _isScanning ? _cyan : Colors.black,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _isScanning ? "STOP SONAR" : "START SONAR",
                        style: TextStyle(
                          color: _isScanning ? _cyan : Colors.black,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            const SizedBox(height: 28),

            // ── Device list ─────────────────────────────────────────
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Container(
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: devices.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.wifi_tethering_off,
                                  size: 36,
                                  color: Colors.white.withOpacity(0.12)),
                              const SizedBox(height: 12),
                              Text(
                                _isScanning ? "RECHERCHE EN COURS..." : "SONAR DÉSACTIVÉ",
                                style: TextStyle(
                                  color: Colors.white.withOpacity(0.25),
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                  letterSpacing: 2,
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          itemCount: devices.length,
                          separatorBuilder: (_, __) =>
                              Divider(height: 1, color: _border),
                          itemBuilder: (context, i) {
                            final d = devices[i].device;
                            final rssi = devices[i].rssi;
                            final isSelected = _selectedDeviceId == d.remoteId.str;
                            return _DeviceTile(
                              name: d.platformName.isEmpty
                                  ? "PC-ARCH"
                                  : d.platformName.toUpperCase(),
                              address: d.remoteId.str,
                              rssi: rssi,
                              isSelected: isSelected,
                              onTap: () => _connectAndSelect(d),
                            );
                          },
                        ),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ── QR pairing button ───────────────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: GestureDetector(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const Pairing()),
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  decoration: BoxDecoration(
                    color: _card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _cyan.withOpacity(0.35)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.qr_code_scanner, color: _cyan, size: 22),
                      const SizedBox(width: 12),
                      const Text(
                        "SCANNER QR CODE D'APPAIRAGE",
                        style: TextStyle(
                          color: _cyan,
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.5,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            const SizedBox(height: 24),
          ],
        ),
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
    required this.onTap,
  });

  final String name;
  final String address;
  final int rssi;
  final bool isSelected;
  final VoidCallback onTap;

  static const Color _cyan = Color(0xFF64FFDA);

  Color _rssiColor() {
    if (rssi >= -60) return _cyan;
    if (rssi >= -75) return Colors.orange;
    return Colors.redAccent;
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 36, height: 36,
              decoration: BoxDecoration(
                color: isSelected ? _cyan.withOpacity(0.12) : Colors.white.withOpacity(0.04),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: isSelected ? _cyan.withOpacity(0.5) : Colors.white.withOpacity(0.1)),
              ),
              child: Icon(Icons.computer,
                  size: 18,
                  color: isSelected ? _cyan : Colors.white38),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      style: TextStyle(
                        color: isSelected ? _cyan : Colors.white,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      )),
                  const SizedBox(height: 2),
                  Text(address,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.35),
                        fontFamily: 'monospace',
                        fontSize: 10,
                      )),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text("$rssi dBm",
                    style: TextStyle(
                      color: _rssiColor(),
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    )),
                const SizedBox(height: 4),
                if (isSelected)
                  Icon(Icons.check_circle, color: _cyan, size: 16),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
