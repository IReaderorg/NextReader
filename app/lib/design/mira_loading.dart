part of 'mira.dart';

const _poses = [MiraPose.loading, MiraPose.reading, MiraPose.waving];

class _MiraLoading extends StatefulWidget {
  const _MiraLoading({required this.size});

  final double size;

  @override
  State<_MiraLoading> createState() => _MiraLoadingState();
}

class _MiraLoadingState extends State<_MiraLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 7800),
  );
  int _ready = 1;

  @override
  void initState() {
    super.initState();
    _clock
      ..addListener(_preparePose)
      ..repeat();
  }

  // Start with just the familiar loading art. Give the next local image a
  // little time to decode before its entrance, only for longer waits.
  void _preparePose() {
    if (_clock.value * _poses.length < _ready - .2) return;
    setState(() => _ready++);
    if (_ready == _poses.length) _clock.removeListener(_preparePose);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: _TurningPages(
            _clock,
            rtl,
            Theme.of(context).colorScheme.primary,
          ),
          // Flow isolates the stills and moves their layers at paint time.
          child: Flow(
            delegate: _MiraFlight(_clock, rtl),
            children: [
              for (var i = 0; i < _ready; i++)
                Mira._artwork(context, _poses[i].name, widget.size),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiraFlight extends FlowDelegate {
  _MiraFlight(this.clock, this.rtl) : super(repaint: clock);

  final Animation<double> clock;
  final bool rtl;

  @override
  void paintChildren(FlowPaintingContext context) {
    final phase = clock.value * _poses.length;
    final current = phase.floor() % _poses.length;
    final next = (current + 1) % _poses.length;
    final t = phase % 1;
    final arc = math.sin(math.pi * t);
    final turn = arc * math.sin(2 * math.pi * t) * (rtl ? -1 : 1);
    final beat = arc * math.sin(4 * math.pi * t);
    final lift = arc * arc;

    // Hover towards the lights, follow two lines of print, then wave twice.
    // Each gesture settles at the same neutral pose for the short dissolve.
    final (dx, dy, angle) = switch (_poses[current]) {
      MiraPose.loading => (.052 * turn, -.046 * lift + .013 * beat, .10 * turn),
      MiraPose.reading => (.015 * turn, .012 * beat, -.075 * turn),
      _ => (.018 * turn, -.032 * lift + .013 * beat, .11 * beat - .025 * lift),
    };
    final side = context.size.shortestSide;
    final center = context.size.center(Offset.zero);
    // The feet in each transparent asset share the same baseline.
    final transform = Matrix4.identity()
      ..translateByDouble(
        center.dx + side * dx,
        center.dy + side * (.34 + dy),
        0,
        1,
      )
      ..rotateZ(angle)
      ..scaleByDouble(.94, .94, 1, 1)
      ..translateByDouble(-center.dx, -center.dy - side * .405, 0, 1);
    final mix = next < context.childCount && t > .93 ? (t - .93) / .07 : 0.0;
    context.paintChild(
      math.min(current, context.childCount - 1),
      transform: transform,
      opacity: 1 - mix,
    );
    if (mix > 0) {
      context.paintChild(next, transform: transform, opacity: mix);
    }
  }

  @override
  bool shouldRepaint(_MiraFlight oldDelegate) =>
      clock != oldDelegate.clock || rtl != oldDelegate.rtl;
}

/// An indeterminate page turn. Mirror the book, never the mascot artwork.
class _TurningPages extends CustomPainter {
  _TurningPages(this.clock, this.rtl, this.ink) : super(repaint: clock);

  final Animation<double> clock;
  final bool rtl;
  final Color ink;

  static final _book = Path()
    ..moveTo(-.17, -.014)
    ..quadraticBezierTo(-.08, -.044, 0, 0)
    ..quadraticBezierTo(.08, -.044, .17, -.014);
  final _page = Path();
  final _pen = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = .014;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    if (side <= 0) return;
    final center = size.center(Offset.zero);
    final turn = math.pi * ((clock.value * _poses.length * 2) % 1);
    final edge = math.cos(turn);
    final lift = math.sin(turn);
    canvas.save();
    canvas.translate(center.dx, center.dy + side * .45);
    canvas.scale(rtl ? -side : side, side);
    canvas.drawPath(_book, _pen..color = ink.withValues(alpha: .45));
    _page
      ..reset()
      ..moveTo(0, 0)
      ..quadraticBezierTo(
        .08 * edge,
        -.044 - .027 * lift,
        .17 * edge,
        -.014 - .073 * lift,
      );
    canvas.drawPath(_page, _pen..color = ink);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TurningPages oldDelegate) =>
      clock != oldDelegate.clock ||
      rtl != oldDelegate.rtl ||
      ink != oldDelegate.ink;
}
