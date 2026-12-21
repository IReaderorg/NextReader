import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

/// The regular label only rebuilds at a minute boundary. Elapsed time is a
/// separate 24 px indicator updated once per second while visible.
class ReaderTime extends StatefulWidget {
  const ReaderTime({super.key, this.elapsed, this.estimatedMinutes});
  final Duration Function()? elapsed;
  final int? estimatedMinutes;
  @override
  State<ReaderTime> createState() => _ReaderTimeState();
}

class _ReaderTimeState extends State<ReaderTime> {
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(ReaderTime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.elapsed == null) != (widget.elapsed == null)) {
      _timer?.cancel();
      _schedule();
    }
  }

  void _schedule() {
    final elapsed = widget.elapsed?.call();
    final now = DateTime.now();
    final delay = elapsed == null
        ? 60000 - now.second * 1000 - now.millisecond
        : 1000 - elapsed.inMilliseconds.remainder(1000);
    _timer = Timer(Duration(milliseconds: delay), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = widget.elapsed?.call();
    if (elapsed == null) {
      return Text(
        TimeOfDay.now().format(context),
        key: const Key('reader-time'),
      );
    }
    final strings = context.l10n;
    String digits(int value, {bool pad = false}) => pad && value < 10
        ? '${strings.formatNumber(0)}${strings.formatNumber(value)}'
        : strings.formatNumber(value);
    final hours = elapsed.inHours;
    final time = [
      if (hours > 0) digits(hours),
      digits(elapsed.inMinutes % 60, pad: hours > 0),
      digits(elapsed.inSeconds % 60, pad: true),
    ].join(':');
    final estimate = widget.estimatedMinutes;
    final detail = estimate == null || estimate <= 0
        ? time
        : '$time · ${strings.optionsReadingMinutes(estimate)}';
    return Tooltip(
      message: detail,
      excludeFromSemantics: true,
      child: Semantics(
        label: strings.showReadingTime,
        value: detail,
        child: CustomPaint(
          key: const Key('reader-session-clock'),
          size: const Size.square(24),
          painter: _SessionDial(
            elapsed.inSeconds % 60,
            DefaultTextStyle.of(context).style.color ??
                Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}

class _SessionDial extends CustomPainter {
  const _SessionDial(this.seconds, this.color);
  final int seconds;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 1;
    final circle = Rect.fromCircle(center: center, radius: radius);
    final angle = seconds * math.pi / 30;
    const top = -math.pi / 2;
    final ink = Paint()..color = color.withValues(alpha: .12);
    canvas.drawCircle(center, radius, ink);
    canvas.drawArc(
      circle,
      top,
      angle,
      true,
      ink..color = color.withValues(alpha: .72),
    );
    canvas.drawCircle(
      center,
      radius,
      ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: .52),
    );
    ink
      ..color = color
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      center,
      center + Offset.fromDirection(top, radius * .54),
      ink,
    );
    canvas.drawLine(
      center,
      center + Offset.fromDirection(top + angle, radius * .84),
      ink,
    );
  }

  @override
  bool shouldRepaint(_SessionDial oldDelegate) =>
      oldDelegate.seconds != seconds || oldDelegate.color != color;
}
