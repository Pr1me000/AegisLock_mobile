import 'package:flutter/material.dart';

import '../windows_unlock_service.dart';

const Color _accent = Color(0xFF4F7EFF);
const Color _green  = Color(0xFF4CAF82);
const Color _bg     = Color(0xFF0B0D14);
const Color _card   = Color(0xFF111520);
const Color _border = Color(0xFF1C2035);

/// Écran de déverrouillage Windows par challenge-response ECDSA.
///
/// Lance [WindowsUnlockService] dès l'ouverture : connexion au PC, attente du
/// nonce, signature biométrique, renvoi de la signature. L'utilisateur doit
/// déclencher l'unlock côté PC (clic sur la tuile AegisLock à l'écran de
/// verrouillage) une fois le téléphone « en attente du PC ».
class WindowsUnlockScreen extends StatefulWidget {
  final String deviceId;
  final String deviceName;
  const WindowsUnlockScreen({
    super.key,
    required this.deviceId,
    required this.deviceName,
  });

  @override
  State<WindowsUnlockScreen> createState() => _WindowsUnlockScreenState();
}

class _WindowsUnlockScreenState extends State<WindowsUnlockScreen> {
  WindowsUnlockState _state = const WindowsUnlockState(WindowsUnlockPhase.connecting);
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    if (_running) return;
    setState(() {
      _running = true;
      _state = const WindowsUnlockState(WindowsUnlockPhase.connecting);
    });
    await WindowsUnlockService.run(
      deviceId: widget.deviceId,
      onState: (s) {
        if (!mounted) return;
        setState(() => _state = s);
      },
    );
    if (!mounted) return;
    setState(() => _running = false);
    if (_state.phase == WindowsUnlockPhase.success) {
      await Future.delayed(const Duration(milliseconds: 1200));
      if (mounted) Navigator.of(context).pop(true);
    }
  }

  ({IconData icon, Color color, String title, String subtitle}) get _visual {
    switch (_state.phase) {
      case WindowsUnlockPhase.connecting:
        return (icon: Icons.bluetooth_searching, color: _accent,
            title: "Connexion au PC…", subtitle: widget.deviceName);
      case WindowsUnlockPhase.discovering:
        return (icon: Icons.manage_search_outlined, color: _accent,
            title: "Découverte du service…", subtitle: widget.deviceName);
      case WindowsUnlockPhase.waitingForPc:
        return (icon: Icons.computer_outlined, color: _accent,
            title: "En attente du PC",
            subtitle: "Cliquez « Déverrouiller via téléphone » sur l'écran de verrouillage du PC.");
      case WindowsUnlockPhase.signing:
        return (icon: Icons.fingerprint, color: _accent,
            title: "Validez votre identité", subtitle: "Authentification biométrique");
      case WindowsUnlockPhase.sending:
        return (icon: Icons.lock_open_outlined, color: _green,
            title: "Envoi de la signature…", subtitle: widget.deviceName);
      case WindowsUnlockPhase.success:
        return (icon: Icons.check_circle_outline, color: _green,
            title: "PC déverrouillé", subtitle: widget.deviceName);
      case WindowsUnlockPhase.failed:
        return (icon: Icons.error_outline, color: Colors.redAccent,
            title: "Échec", subtitle: _state.message ?? "Réessayez.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _visual;
    final bool isFailed  = _state.phase == WindowsUnlockPhase.failed;
    final bool isSuccess = _state.phase == WindowsUnlockPhase.success;
    final bool spinning  = _running && !isFailed && !isSuccess;

    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white54, size: 20),
          onPressed: () => Navigator.of(context).pop(false),
        ),
        title: const Text("Déverrouillage Windows",
            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 92, height: 92,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (spinning)
                      SizedBox(
                        width: 92, height: 92,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: v.color.withValues(alpha: 0.5),
                        ),
                      ),
                    Container(
                      width: 72, height: 72,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: v.color.withValues(alpha: 0.1),
                        border: Border.all(color: v.color.withValues(alpha: 0.4), width: 1.5),
                      ),
                      child: Icon(v.icon, color: v.color, size: 32),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              Text(v.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Text(v.subtitle,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.5), fontSize: 13, height: 1.4)),
              const SizedBox(height: 36),
              if (isFailed)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _Btn(
                      label: "Réessayer",
                      color: _accent,
                      filled: true,
                      onTap: _start,
                    ),
                    const SizedBox(width: 12),
                    _Btn(
                      label: "Fermer",
                      color: Colors.white30,
                      filled: false,
                      onTap: () => Navigator.of(context).pop(false),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Btn extends StatelessWidget {
  final String label;
  final Color color;
  final bool filled;
  final VoidCallback onTap;
  const _Btn({
    required this.label,
    required this.color,
    required this.filled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
        decoration: BoxDecoration(
          color: filled ? color.withValues(alpha: 0.12) : _card,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: filled ? color.withValues(alpha: 0.4) : _border),
        ),
        child: Text(label,
            style: TextStyle(
                color: filled ? color : Colors.white60,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
      ),
    );
  }
}
