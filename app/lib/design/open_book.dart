// Flutter port of the original IReader ReadingEmptyState.kt artwork.
// The paths are constant. Recolor them when the app palette changes.
import 'package:material_ui/material_ui.dart';

class OpenBookIllustration extends StatelessWidget {
  const OpenBookIllustration({super.key, this.badge});
  final IconData? badge;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox(
        width: 200,
        height: 144,
        child: CustomPaint(
          painter: _BookArt(colors.primary),
          child: badge == null
              ? null
              : Align(
                  alignment: AlignmentDirectional.bottomEnd,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 12),
                    child: CircleAvatar(
                      radius: 24,
                      backgroundColor: colors.primary,
                      foregroundColor: colors.onPrimary,
                      child: Icon(badge, size: 24),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _BookArt extends CustomPainter {
  const _BookArt(this.ink);
  final Color ink;
  static final glow = Path()
    ..moveTo(26, 89)
    ..cubicTo(13, 47, 51, 10, 95, 11)
    ..cubicTo(149, 11, 191, 46, 174, 99)
    ..quadraticBezierTo(166, 120, 139, 123)
    ..lineTo(60, 123)
    ..quadraticBezierTo(33, 119, 26, 89)
    ..close();
  static final shadow = Path()
    ..moveTo(13, 123)
    ..quadraticBezierTo(100, 112, 187, 123)
    ..quadraticBezierTo(100, 135, 13, 123)
    ..close();
  static final cover = Path()
    ..moveTo(17, 57)
    ..quadraticBezierTo(16, 51, 23, 51)
    ..quadraticBezierTo(65, 48, 100, 65)
    ..quadraticBezierTo(135, 48, 177, 51)
    ..quadraticBezierTo(184, 51, 183, 57)
    ..lineTo(177, 110)
    ..quadraticBezierTo(177, 116, 171, 116)
    ..quadraticBezierTo(132, 111, 107, 122)
    ..quadraticBezierTo(100, 127, 93, 122)
    ..quadraticBezierTo(68, 111, 29, 116)
    ..quadraticBezierTo(23, 116, 23, 110)
    ..close();
  static final edges = Path()
    ..moveTo(24, 51)
    ..quadraticBezierTo(67, 45, 100, 64)
    ..quadraticBezierTo(133, 45, 176, 51)
    ..lineTo(171, 110)
    ..quadraticBezierTo(127, 105, 100, 119)
    ..quadraticBezierTo(73, 105, 29, 110)
    ..close();
  static final left = Path()
    ..moveTo(30, 40)
    ..quadraticBezierTo(71, 36, 100, 58)
    ..lineTo(100, 116)
    ..quadraticBezierTo(76, 99, 34, 104)
    ..close();
  static final right = Path()
    ..moveTo(100, 58)
    ..quadraticBezierTo(129, 36, 170, 40)
    ..lineTo(166, 104)
    ..quadraticBezierTo(124, 99, 100, 116)
    ..close();
  static final fold = Path()
    ..moveTo(88, 50)
    ..lineTo(100, 58)
    ..lineTo(112, 50)
    ..lineTo(107, 111)
    ..lineTo(100, 116)
    ..lineTo(93, 111)
    ..close();
  static final script = Path()
    ..moveTo(45, 58)
    ..quadraticBezierTo(69, 57, 83, 67)
    ..lineTo(83, 70)
    ..quadraticBezierTo(67, 61, 45, 61)
    ..close()
    ..moveTo(46, 69)
    ..quadraticBezierTo(66, 68, 84, 78)
    ..lineTo(84, 81)
    ..quadraticBezierTo(66, 72, 46, 72)
    ..close()
    ..moveTo(47, 80)
    ..quadraticBezierTo(60, 79, 71, 84)
    ..lineTo(71, 87)
    ..quadraticBezierTo(59, 83, 47, 83)
    ..close()
    ..moveTo(117, 78)
    ..quadraticBezierTo(132, 69, 153, 69)
    ..lineTo(153, 72)
    ..quadraticBezierTo(132, 72, 117, 81)
    ..close()
    ..moveTo(117, 89)
    ..quadraticBezierTo(131, 81, 146, 81)
    ..lineTo(146, 84)
    ..quadraticBezierTo(131, 84, 117, 92)
    ..close();
  static final bookmark = Path()
    ..moveTo(129, 43)
    ..quadraticBezierTo(137, 41, 144, 40)
    ..lineTo(143, 66)
    ..lineTo(136, 61)
    ..lineTo(128, 68)
    ..close();
  static final stars = Path()
    ..moveTo(64, 7)
    ..quadraticBezierTo(65, 18, 75, 19)
    ..quadraticBezierTo(65, 20, 64, 31)
    ..quadraticBezierTo(63, 20, 53, 19)
    ..quadraticBezierTo(63, 18, 64, 7)
    ..close()
    ..moveTo(179, 23)
    ..quadraticBezierTo(180, 30, 187, 31)
    ..quadraticBezierTo(180, 32, 179, 39)
    ..quadraticBezierTo(178, 32, 171, 31)
    ..quadraticBezierTo(178, 30, 179, 23)
    ..close()
    ..moveTo(12, 92)
    ..quadraticBezierTo(13, 100, 20, 101)
    ..quadraticBezierTo(13, 102, 12, 110)
    ..quadraticBezierTo(11, 102, 4, 101)
    ..quadraticBezierTo(11, 100, 12, 92)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 200, size.height / 144);
    final paper = Color.lerp(ink, Colors.white, .96)!;
    final brush = Paint();
    void fill(Path path, Color color) =>
        canvas.drawPath(path, brush..color = color);
    fill(glow, ink.withValues(alpha: .08));
    fill(shadow, ink.withValues(alpha: .13));
    fill(cover, ink);
    fill(edges, Color.lerp(ink, paper, .62)!);
    fill(left, Color.lerp(ink, paper, .90)!);
    fill(right, paper);
    fill(fold, ink.withValues(alpha: .08));
    fill(script, ink.withValues(alpha: .36));
    fill(bookmark, const Color(0xffe58f43));
    fill(stars, ink.withValues(alpha: .78));
  }

  @override
  bool shouldRepaint(_BookArt oldDelegate) => oldDelegate.ink != ink;
}
