import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class OnboardingScreen extends StatefulWidget {
  final VoidCallback onFinish;
  const OnboardingScreen({super.key, required this.onFinish});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  int _index = 0;
  final PageController _ctrl = PageController();

  static const Color _accent = Color(0xFF4067D0);
  static const Color _bg     = Color(0xFF0B0D12);

  static const _slides = [
    _Slide(
      icon: Icons.shield_outlined,
      title: "Aegis Lock",
      body: "Verrouillez votre PC depuis votre téléphone\nvia Bluetooth chiffré, sans réseau.",
    ),
    _Slide(
      icon: Icons.fingerprint,
      title: "Biométrie",
      body: "L'accès est protégé par empreinte ou Face ID.\nPersonne d'autre ne peut ouvrir l'app.",
    ),
    _Slide(
      icon: Icons.lock_outline,
      title: "Verrou à la demande",
      body: "Appuyez sur le bouton principal pour envoyer\nun signal BLE chiffré et verrouiller le PC.",
    ),
    _Slide(
      icon: Icons.sensors_outlined,
      title: "Verrou automatique",
      body: "Votre PC se verrouille seul quand vous\nquittez sa portée. Configurable dans Aegis.",
    ),
    _Slide(
      icon: Icons.qr_code_scanner,
      title: "Appairage",
      body: "Onglet Sonar → scan BLE, puis scannez\nle QR de l'app desktop pour associer le PC.",
    ),
  ];

  void _goTo(int i) {
    if (i < 0 || i >= _slides.length) return;
    setState(() => _index = i);
    _ctrl.animateToPage(i,
        duration: const Duration(milliseconds: 240), curve: Curves.easeInOut);
  }

  Future<void> _finish() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_done', true);
    widget.onFinish();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLast = _index == _slides.length - 1;

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          children: [
            // ── Progress bars + skip ─────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      children: List.generate(_slides.length, (i) {
                        return Expanded(
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 250),
                            height: 2,
                            margin: const EdgeInsets.only(right: 4),
                            decoration: BoxDecoration(
                              color: i <= _index
                                  ? _accent
                                  : Colors.white.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(1),
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                  const SizedBox(width: 16),
                  GestureDetector(
                    onTap: _finish,
                    behavior: HitTestBehavior.opaque,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        "Passer",
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.35),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ── Slides ───────────────────────────────────────────
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) {
                  final half = MediaQuery.of(context).size.width / 2;
                  d.globalPosition.dx < half
                      ? _goTo(_index - 1)
                      : _goTo(_index + 1);
                },
                child: PageView(
                  controller: _ctrl,
                  physics: const NeverScrollableScrollPhysics(),
                  onPageChanged: (i) => setState(() => _index = i),
                  children: _slides.map((s) => _SlidePage(slide: s)).toList(),
                ),
              ),
            ),

            // ── Bottom ────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 0, 28, 36),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: isLast
                    ? SizedBox(
                        key: const ValueKey('btn'),
                        width: double.infinity,
                        child: GestureDetector(
                          onTap: _finish,
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 15),
                            decoration: BoxDecoration(
                              color: _accent,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Text(
                              "Commencer",
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                      )
                    : Row(
                        key: const ValueKey('dots'),
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(_slides.length, (i) {
                          final active = i == _index;
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 250),
                            width: active ? 18 : 5,
                            height: 5,
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            decoration: BoxDecoration(
                              color: active
                                  ? _accent
                                  : Colors.white.withOpacity(0.18),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          );
                        }),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Slide {
  final IconData icon;
  final String title;
  final String body;
  const _Slide({required this.icon, required this.title, required this.body});
}

class _SlidePage extends StatelessWidget {
  final _Slide slide;
  const _SlidePage({required this.slide, super.key});

  static const Color _accent = Color(0xFF4067D0);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 36),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 96, height: 96,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _accent.withOpacity(0.08),
              border: Border.all(color: _accent.withOpacity(0.2)),
            ),
            child: Icon(slide.icon, size: 42, color: _accent),
          ),
          const SizedBox(height: 36),
          Text(
            slide.title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          Text(
            slide.body,
            style: TextStyle(
              color: Colors.white.withOpacity(0.45),
              fontSize: 15,
              height: 1.6,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
