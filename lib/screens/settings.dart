import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _nameController = TextEditingController();
  String _desktopPayloadMode = 'id_pin';
  bool _saved = false;

  static const Color _cyan   = Color(0xFF64FFDA);
  static const Color _bg     = Color(0xFF0F1115);
  static const Color _card   = Color(0xFF161920);
  static const Color _border = Color(0xFF1E2530);

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _nameController.text = prefs.getString('display_name') ?? "AegisPhone-PRIME";
      _desktopPayloadMode  = prefs.getString('desktop_payload_mode') ?? 'id_pin';
    });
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

  @override
  Widget build(BuildContext context) {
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
                      color: _cyan.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _cyan.withOpacity(0.3)),
                    ),
                    child: const Icon(Icons.tune, color: _cyan, size: 20),
                  ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text("CONFIG",
                          style: TextStyle(
                              color: Colors.white,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              letterSpacing: 4)),
                      Text("PARAMÈTRES SYSTÈME",
                          style: TextStyle(
                              color: Colors.white.withOpacity(0.35),
                              fontFamily: 'monospace',
                              fontSize: 10,
                              letterSpacing: 2)),
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 36),

              // ── Section: Identity ────────────────────────────────
              _SectionLabel(label: "IDENTITÉ"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("NOM D'AFFICHAGE",
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.5),
                          fontFamily: 'monospace',
                          fontSize: 10,
                          letterSpacing: 2,
                        )),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _nameController,
                            onSubmitted: _saveDisplayName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontFamily: 'monospace',
                              fontSize: 14,
                            ),
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: Colors.black.withOpacity(0.4),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 12),
                              hintText: "AegisPhone-...",
                              hintStyle: TextStyle(
                                  color: Colors.white.withOpacity(0.2),
                                  fontFamily: 'monospace'),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: _border),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: _cyan.withOpacity(0.6)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        GestureDetector(
                          onTap: () => _saveDisplayName(_nameController.text),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 300),
                            width: 44, height: 44,
                            decoration: BoxDecoration(
                              color: _saved ? _cyan.withOpacity(0.15) : _cyan,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              _saved ? Icons.check : Icons.save_outlined,
                              color: _saved ? _cyan : Colors.black,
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
                          Icon(Icons.check_circle_outline, color: _cyan, size: 13),
                          const SizedBox(width: 6),
                          Text("Sauvegardé",
                              style: TextStyle(
                                  color: _cyan,
                                  fontFamily: 'monospace',
                                  fontSize: 11)),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 28),

              // ── Section: Protocol ────────────────────────────────
              _SectionLabel(label: "PROTOCOLE"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("FORMAT PHASE 2 (PAYLOAD CHIFFRÉ)",
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.5),
                          fontFamily: 'monospace',
                          fontSize: 10,
                          letterSpacing: 2,
                        )),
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
                        color: Colors.black.withOpacity(0.3),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _border),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.info_outline,
                              color: Colors.white.withOpacity(0.3),
                              size: 14),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              "Le payload est chiffré en AES-256-GCM avant d'être diffusé dans manufacturerData.",
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.35),
                                fontFamily: 'monospace',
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

              const SizedBox(height: 36),

              // ── Section: About ───────────────────────────────────
              _SectionLabel(label: "SYSTÈME"),
              const SizedBox(height: 12),
              _Card(
                child: Column(
                  children: [
                    _InfoRow(label: "PROTOCOLE", value: "BLE 5.0 + ECIES/AES-GCM"),
                    const SizedBox(height: 12),
                    _InfoRow(label: "PHASE 0", value: "GATT — appairage PIN"),
                    const SizedBox(height: 12),
                    _InfoRow(label: "PHASE 1", value: "GATT — échange ECDH P-256"),
                    const SizedBox(height: 12),
                    _InfoRow(label: "PHASE 2", value: "Advertisement — commandes"),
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
        Text(label,
            style: TextStyle(
              color: Colors.white.withOpacity(0.3),
              fontFamily: 'monospace',
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 3,
            )),
        const SizedBox(width: 12),
        Expanded(
          child: Container(height: 1, color: const Color(0xFF1E2530)),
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
        border: Border.all(color: const Color(0xFF1E2530)),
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

  static const Color _cyan = Color(0xFF64FFDA);

  @override
  Widget build(BuildContext context) {
    final selected = value == groupValue;
    return GestureDetector(
      onTap: () => onChanged(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? _cyan.withOpacity(0.07) : Colors.black.withOpacity(0.2),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? _cyan.withOpacity(0.4) : const Color(0xFF1E2530),
          ),
        ),
        child: Row(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 16, height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? _cyan : Colors.transparent,
                border: Border.all(
                    color: selected ? _cyan : Colors.white30, width: 1.5),
              ),
              child: selected
                  ? const Icon(Icons.circle, size: 8, color: Colors.black)
                  : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label,
                      style: TextStyle(
                        color: selected ? _cyan : Colors.white,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      )),
                  Text(description,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.35),
                        fontFamily: 'monospace',
                        fontSize: 10,
                      )),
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
        Text(label,
            style: TextStyle(
              color: Colors.white.withOpacity(0.35),
              fontFamily: 'monospace',
              fontSize: 10,
              letterSpacing: 1,
            )),
        Text(value,
            style: const TextStyle(
              color: Colors.white70,
              fontFamily: 'monospace',
              fontSize: 11,
            )),
      ],
    );
  }
}
