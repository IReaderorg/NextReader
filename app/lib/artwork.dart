import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Draw at a fixed aspect ratio so the moon stays round as the window changes.
class FerryArt extends CustomPainter {
  const FerryArt();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.max(size.width / 680, size.height / 340);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(
      (size.width - 680 * scale) * .66,
      (size.height - 340 * scale) / 2,
    );
    canvas.scale(scale);
    final paint = Paint();
    const sky = Rect.fromLTWH(0, 0, 680, 340);
    paint.shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xff173b50), Color(0xff427984), Color(0xffe7af75)],
      stops: [0, .45, .72],
    ).createShader(sky);
    canvas.drawRect(sky, paint);
    paint.shader = null;
    final random = math.Random(12);
    for (var i = 0; i < 70; i++) {
      canvas.drawCircle(
        Offset(random.nextDouble() * 680, random.nextDouble() * 130),
        random.nextDouble() * 1.1,
        paint..color = const Color(0x99ffefd1),
      );
    }
    const moon = Offset(460, 106);
    canvas.drawCircle(moon, 68, paint..color = const Color(0x15ffdfab));
    canvas.drawCircle(moon, 54, paint..color = const Color(0xffffe3aa));
    for (var layer = 0; layer < 3; layer++) {
      final ridge = Path()..moveTo(0, 218);
      for (var x = 0; x <= 680; x += 2) {
        final y =
            151 +
            layer * 24 +
            16 * math.sin(x / 48 + layer * 2) +
            7 * math.cos(x / 21 + layer) +
            random.nextDouble() * 4;
        ridge.lineTo(x.toDouble(), y);
      }
      ridge
        ..lineTo(680, 220)
        ..close();
      canvas.drawPath(
        ridge,
        paint
          ..color = const [
            Color(0xff587879),
            Color(0xff305762),
            Color(0xff193f48),
          ][layer],
      );
    }
    canvas.drawRect(
      const Rect.fromLTWH(0, 215, 680, 125),
      paint..color = const Color(0xff24515c),
    );
    for (var i = 0; i < 200; i++) {
      final y = random.nextDouble() * 125;
      final light = i.isEven;
      final x = light
          ? 460 + (random.nextDouble() - .5) * (y * .7 + 24)
          : random.nextDouble() * 680;
      canvas.drawRect(
        Rect.fromLTWH(
          x,
          215 + y,
          random.nextDouble() * 35 + 2,
          random.nextDouble() * 2,
        ),
        paint
          ..color = light ? const Color(0x88ffcc89) : const Color(0x55448085),
      );
    }
    for (var i = 0; i < 40; i++) {
      final x = 568 + random.nextDouble() * 140;
      final h = (x - 550) * (.3 + random.nextDouble() * .85);
      final pine = Path()
        ..moveTo(x, 217 - h)
        ..lineTo(x - h * .16, 220)
        ..lineTo(x + h * .16, 220)
        ..close();
      canvas.drawPath(pine, paint..color = const Color(0xff102f33));
    }
    canvas.drawPath(
      Path()
        ..moveTo(320, 253)
        ..lineTo(430, 253)
        ..lineTo(413, 267)
        ..lineTo(333, 267)
        ..close(),
      paint..color = const Color(0xff091f29),
    );
    canvas.drawRect(const Rect.fromLTWH(338, 234, 69, 19), paint);
    canvas.drawRect(const Rect.fromLTWH(350, 218, 25, 18), paint);
    canvas.drawRect(const Rect.fromLTWH(380, 205, 2, 35), paint);
    canvas.drawCircle(
      const Offset(381, 205),
      2,
      paint..color = const Color(0xffffac6e),
    );
    for (var i = 0; i < 6; i++) {
      canvas.drawRect(
        Rect.fromLTWH(343 + i * 10, 239, 7, 8),
        paint..color = const Color(0xffffdf89),
      );
    }
    canvas.drawRect(const Rect.fromLTWH(354, 222, 17, 7), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(FerryArt oldDelegate) => false;
}

class CoverArt extends CustomPainter {
  const CoverArt({required this.orchard});
  final bool orchard;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 70, size.height / 96);
    final paint = Paint()..color = Color(orchard ? 0xffe5b777 : 0xff344861);
    canvas.drawRect(const Rect.fromLTWH(0, 0, 70, 96), paint);
    if (orchard) {
      for (final p in const [Offset(8, 8), Offset(48, 56), Offset(0, 79)]) {
        canvas.drawCircle(p, 28, paint..color = const Color(0xff354f38));
        canvas.drawCircle(p, 16, paint..color = const Color(0xffcf5438));
        canvas.drawOval(
          Rect.fromCenter(center: p.translate(10, -17), width: 20, height: 9),
          paint..color = const Color(0xff93a45c),
        );
      }
    } else {
      canvas.drawCircle(
        const Offset(47, 28),
        16,
        paint..color = const Color(0xfff7d6a2),
      );
      for (var y = 38; y < 110; y += 7) {
        final wave = Path()
          ..moveTo(0, y.toDouble())
          ..relativeCubicTo(32, -30, 46, 30, 70, 0);
        canvas.drawPath(
          wave,
          paint
            ..color = const Color(0xff8fb8c1)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
    }
  }

  @override
  bool shouldRepaint(CoverArt oldDelegate) => oldDelegate.orchard != orchard;
}
