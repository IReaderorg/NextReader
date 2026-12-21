import 'package:material_ui/material_ui.dart';

import '../domain/reader_options.dart';

/// Flutter paints the position indicator. A separate hit area implements
/// the three reader drag preferences without enabling desktop bars twice.
class ReaderScrollbar extends StatefulWidget {
  const ReaderScrollbar({
    super.key,
    required this.controller,
    required this.options,
    required this.child,
    this.onMetrics,
  });
  final ScrollController controller;
  final ReaderOptions options;
  final Widget child;
  final void Function(ScrollMetrics metrics, {required bool moved})? onMetrics;

  @override
  State<ReaderScrollbar> createState() => _ReaderScrollbarState();
}

class _ReaderScrollbarState extends State<ReaderScrollbar> {
  final _metrics = ValueNotifier<ScrollMetrics?>(null);

  void _report(ScrollMetrics metrics, {required bool moved}) {
    widget.onMetrics?.call(metrics, moved: moved);
    // The track fills the viewport. Only a partial grip moves every frame.
    if (!moved || widget.options.dragMode == DragMode.thumb) {
      _metrics.value = metrics;
    }
  }

  @override
  void dispose() {
    _metrics.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: widget.child,
    );
    final mode = widget.options.dragMode;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (event) {
        if (event.depth == 0) _report(event.metrics, moved: false);
        return false;
      },
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          if (event.depth == 0) _report(event.metrics, moved: true);
          return false;
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.options.showScrollbar)
              RawScrollbar(
                controller: widget.controller,
                interactive: false,
                thumbVisibility: true,
                thickness: widget.options.scrollbarWidth.toDouble(),
                crossAxisMargin: widget.options.scrollbarPadding.toDouble(),
                minThumbLength: 48,
                padding: EdgeInsets.zero,
                thumbColor: Theme.of(context).colorScheme.primary
                    .withValues(alpha: .7),
                child: child,
              )
            else
              child,
            if (widget.options.showScrollbar && mode != DragMode.disabled)
              PositionedDirectional(
                end: 0,
                top: 0,
                bottom: 0,
                width: 16,
                child: ValueListenableBuilder<ScrollMetrics?>(
                  valueListenable: _metrics,
                  builder: (_, metrics, _) => _grip(metrics, mode),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _grip(ScrollMetrics? metrics, DragMode mode) {
    if (metrics == null) return const SizedBox.shrink();
    final view = metrics.viewportDimension;
    final min = metrics.minScrollExtent;
    final max = metrics.maxScrollExtent;
    final extent = max - min;
    if (view <= 48 || extent <= 0 || !extent.isFinite) {
      return const SizedBox.shrink();
    }
    final full = mode == DragMode.full;
    final thumb = (view * view / (extent + view)).clamp(48.0, view);
    final travel = view - thumb;
    final scale = extent / travel;
    double offset(double pixels) => ((pixels - min) / scale).clamp(0.0, travel);
    final controller = widget.controller;
    double thumbTop() =>
        offset(controller.hasClients ? controller.offset : metrics.pixels);
    void jump(double value) {
      if (controller.hasClients) controller.jumpTo(value.clamp(min, max));
    }

    void seek(Offset at) => jump(min + (at.dy - thumb / 2) * scale);
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: full ? 0 : thumbTop(),
          height: full ? view : thumb,
          child: GestureDetector(
            key: const Key('reader-scroll-grip'),
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapUp: full ? (event) => seek(event.localPosition) : null,
            onVerticalDragStart: full
                ? (event) {
                    final y = event.localPosition.dy;
                    final top = thumbTop();
                    if (y < top || y > top + thumb) seek(event.localPosition);
                  }
                : null,
            onVerticalDragUpdate: (event) {
              if (controller.hasClients) {
                jump(controller.offset + event.delta.dy * scale);
              }
            },
          ),
        ),
      ],
    );
  }
}
