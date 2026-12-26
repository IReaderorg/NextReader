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

class _ReaderTimeState extends State<ReaderTime> with WidgetsBindingObserver {
  Timer? _timer;
  bool _visible = false;
  Duration _elapsed = Duration.zero;
  TimeOfDay? _wall;

  bool get _active =>
      _visible &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (!_active) {
      _stop();
    } else if (_timer == null) {
      _sample();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _stop();
    } else if (_visible && _timer == null) {
      _tick();
    }
  }

  @override
  void didUpdateWidget(ReaderTime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.elapsed == null) != (widget.elapsed == null)) {
      _stop();
      if (_active) _sample();
    } else if (_active && widget.elapsed != oldWidget.elapsed) {
      // Reader rebuilds can replace the callback. Keep the existing timer.
      _elapsed = widget.elapsed!();
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _tick() {
    _timer = null;
    if (!mounted || !_active) return;
    final previous = (_elapsed.inSeconds, _wall);
    _sample();
    if (previous != (_elapsed.inSeconds, _wall)) setState(() {});
  }

  // Sample the owner once, both for the displayed value and the next
  // boundary. A hidden reader never needs to catch up on missed ticks.
  void _sample() {
    final elapsed = widget.elapsed?.call();
    final int delay;
    if (elapsed == null) {
      final now = DateTime.now();
      _wall = TimeOfDay.fromDateTime(now);
      delay = 60000 - now.second * 1000 - now.millisecond;
    } else {
      _elapsed = elapsed;
      delay = 1000 - elapsed.inMilliseconds.remainder(1000);
    }
    _timer = Timer(Duration(milliseconds: delay), _tick);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.elapsed == null) {
      return Text(
        (_wall ?? TimeOfDay.now()).format(context),
        key: const Key('reader-time'),
      );
    }
    final elapsed = _elapsed;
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
    // Keep clock fields in chronological order next to RTL estimate text.
    final clock = Directionality.of(context) == TextDirection.rtl
        ? '\u2066$time\u2069'
        : time;
    final estimate = widget.estimatedMinutes;
    final detail = estimate == null || estimate <= 0
        ? clock
        : '$clock · ${strings.optionsReadingMinutes(estimate)}';
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return Tooltip(
      message: detail,
      excludeFromSemantics: true,
      child: Semantics(
        label: strings.showReadingTime,
        value: detail,
        child: RepaintBoundary(
          child: CustomPaint(
            key: const Key('reader-session-clock'),
            size: const Size.square(24),
            painter: _SessionDial(
              reducedMotion ? elapsed.inMinutes % 60 : elapsed.inSeconds % 60,
              DefaultTextStyle.of(context).style.color ??
                  Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionDial extends CustomPainter {
  const _SessionDial(this.tick, this.color);
  final int tick;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 1;
    if (radius <= 0) return;
    final circle = Rect.fromCircle(center: center, radius: radius);
    final angle = tick * math.pi / 30;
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
      oldDelegate.tick != tick || oldDelegate.color != color;
}
