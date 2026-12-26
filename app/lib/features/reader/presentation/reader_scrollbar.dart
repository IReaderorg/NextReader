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
    // Drag targets only need rebuilding when the track dimensions change.
    // The thumb follows the controller directly during layout.
    final previous = _metrics.value;
    if (previous == null ||
        previous.viewportDimension != metrics.viewportDimension ||
        previous.minScrollExtent != metrics.minScrollExtent ||
        previous.maxScrollExtent != metrics.maxScrollExtent) {
      _metrics.value = metrics;
    }
  }

  @override
  void didUpdateWidget(ReaderScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) _metrics.value = null;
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
    // Resolve the physical edge once for both the painted thumb and the
    // drag strip. Keep the content's own reading direction unchanged.
    final left = switch (widget.options.scrollbarSide) {
      ReaderScrollbarSide.automatic =>
        Directionality.of(context) == TextDirection.rtl,
      ReaderScrollbarSide.left => true,
      ReaderScrollbarSide.right => false,
    };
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
                scrollbarOrientation: left
                    ? ScrollbarOrientation.left
                    : ScrollbarOrientation.right,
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
              Positioned(
                left: left ? 0 : null,
                right: left ? null : 0,
                top: 0,
                bottom: 0,
                // Keep the full-height strip narrow for text selection. The
                // thumb-only target can extend inward without blocking taps
                // above or below the thumb.
                width: mode == DragMode.full
                    ? (widget.options.scrollbarPadding +
                              widget.options.scrollbarWidth +
                              4)
                          .clamp(16, 48)
                          .toDouble()
                    : 48,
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
    if (view <= 48 || !view.isFinite || extent <= 0 || !extent.isFinite) {
      return const SizedBox.shrink();
    }
    final full = mode == DragMode.full;
    final thumb = (view * view / (extent + view)).clamp(48.0, view);
    final travel = view - thumb;
    if (travel <= 0) return const SizedBox.shrink();
    final scale = extent / travel;
    if (!scale.isFinite) return const SizedBox.shrink();
    final controller = widget.controller;
    void jump(double value) {
      if (controller.positions.length != 1 || !value.isFinite) return;
      final position = controller.position;
      if (!position.hasContentDimensions || !position.hasPixels) return;
      final target = value.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (target != position.pixels) position.jumpTo(target);
    }

    void seek(Offset at) => jump(min + (at.dy - thumb / 2) * scale);
    final grip = GestureDetector(
      key: const Key('reader-scroll-grip'),
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTapUp: full ? (event) => seek(event.localPosition) : null,
      onVerticalDragStart: full
          ? (event) {
              if (controller.positions.length != 1 ||
                  !controller.position.hasPixels) {
                return;
              }
              final y = event.localPosition.dy;
              final top = ((controller.offset - min) / scale).clamp(
                0.0,
                travel,
              );
              if (y < top || y > top + thumb) seek(event.localPosition);
            }
          : null,
      onVerticalDragUpdate: (event) {
        if (controller.positions.length == 1 && controller.position.hasPixels) {
          jump(controller.offset + event.delta.dy * scale);
        }
      },
    );
    if (full) return grip;
    return CustomSingleChildLayout(
      delegate: _ThumbLayout(controller, min, scale, thumb),
      child: grip,
    );
  }
}

class _ThumbLayout extends SingleChildLayoutDelegate {
  _ThumbLayout(this.controller, this.min, this.scale, this.thumb)
    : super(relayout: controller);

  final ScrollController controller;
  final double min, scale, thumb;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: constraints.maxWidth, height: thumb);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    if (controller.positions.length != 1 || !controller.position.hasPixels) {
      return Offset.zero;
    }
    final travel = (size.height - childSize.height).clamp(0.0, size.height);
    return Offset(0, ((controller.offset - min) / scale).clamp(0.0, travel));
  }

  @override
  bool shouldRelayout(_ThumbLayout oldDelegate) =>
      controller != oldDelegate.controller ||
      thumb != oldDelegate.thumb ||
      min != oldDelegate.min ||
      scale != oldDelegate.scale;
}
