import 'package:flutter/material.dart';

enum HintArrowDir { toConfig, toQr }

class HintArrow extends StatefulWidget {
  final Color color;
  final double size;
  final HintArrowDir dir;
  const HintArrow({
    super.key,
    this.color = const Color(0xFF4F7EFF),
    this.size   = 60,
    this.dir    = HintArrowDir.toConfig,
  });

  @override
  State<HintArrow> createState() => _HintArrowState();
}

class _HintArrowState extends State<HintArrow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double>   _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _anim = CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (_, __) => Transform.scale(
        scale: 1.0 + _anim.value * 0.09,
        child: CustomPaint(
          size: Size(widget.size, widget.size),
          painter: _Painter(
            color: widget.color,
            glow:  _anim.value,
            dir:   widget.dir,
          ),
        ),
      ),
    );
  }
}

class _Painter extends CustomPainter {
  final Color         color;
  final double        glow;
  final HintArrowDir  dir;
  const _Painter({required this.color, required this.glow, required this.dir});

  // ── Crochet horizontal→bas (pour l'onglet Config) ──────────────
  // Commence à gauche, va à droite, descend — pointe vers le BAS
  // ── Crochet vertical→droite (pour le bouton QR) ────────────────
  // Commence en haut, descend, va à droite — pointe vers la DROITE

  Path _shaft(Size s) {
    if (dir == HintArrowDir.toConfig) {
      return Path()
        ..moveTo(s.width * 0.12, s.height * 0.14)
        ..quadraticBezierTo(
          s.width * 0.84, s.height * 0.14, // CP : même hauteur → crochet propre, 0 zigzag
          s.width * 0.84, s.height * 0.76,
        );
    } else {
      return Path()
        ..moveTo(s.width * 0.18, s.height * 0.10)
        ..quadraticBezierTo(
          s.width * 0.18, s.height * 0.76, // CP : même abscisse → crochet propre, 0 zigzag
          s.width * 0.82, s.height * 0.76,
        );
    }
  }

  Path _head(Size s) {
    if (dir == HintArrowDir.toConfig) {
      // Pointe vers le BAS en (0.84, 0.76)
      final x = s.width  * 0.84;
      final y = s.height * 0.76;
      return Path()
        ..moveTo(x,                   y + s.height * 0.15)
        ..lineTo(x - s.width * 0.16, y - s.height * 0.01)
        ..lineTo(x + s.width * 0.13, y - s.height * 0.01)
        ..close();
    } else {
      // Pointe vers la DROITE en (0.82, 0.76)
      final x = s.width  * 0.82;
      final y = s.height * 0.76;
      return Path()
        ..moveTo(x + s.width * 0.16, y)
        ..lineTo(x - s.width * 0.01, y - s.height * 0.16)
        ..lineTo(x - s.width * 0.01, y + s.height * 0.13)
        ..close();
    }
  }

  @override
  void paint(Canvas canvas, Size s) {
    final glowOpacity = 0.22 + glow * 0.32;
    final blur        = MaskFilter.blur(BlurStyle.normal, 5 + glow * 6);

    // Halo
    canvas.drawPath(_shaft(s), Paint()
      ..color       = color.withOpacity(glowOpacity)
      ..strokeWidth = 10.0
      ..style       = PaintingStyle.stroke
      ..strokeCap   = StrokeCap.round
      ..maskFilter  = blur);
    canvas.drawPath(_head(s), Paint()
      ..color      = color.withOpacity(glowOpacity)
      ..style      = PaintingStyle.fill
      ..maskFilter = blur);

    // Trait net
    canvas.drawPath(_shaft(s), Paint()
      ..color       = color
      ..strokeWidth = 3.8
      ..style       = PaintingStyle.stroke
      ..strokeCap   = StrokeCap.round
      ..strokeJoin  = StrokeJoin.round);

    // Tête pleine
    canvas.drawPath(_head(s), Paint()..color = color..style = PaintingStyle.fill);
  }

  @override
  bool shouldRepaint(_Painter o) =>
      o.color != color || o.glow != glow || o.dir != dir;
}
