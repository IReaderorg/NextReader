import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../settings.dart';

/// Lazy shared list/grid. The effective layout follows accessibility scaling;
/// item builders always receive the layout the viewport actually uses.
class BookViewport extends StatelessWidget {
  const BookViewport({
    super.key,
    required this.layout,
    required this.columns,
    required this.itemCount,
    required this.itemBuilder,
    this.canDeferBuild,
    this.controller,
    this.coverRatio,
    this.header,
    this.footer,
  });
  final ShelfLayout layout;
  final int columns;
  final int itemCount;
  final Widget Function(BuildContext, int, ShelfLayout) itemBuilder;

  /// Only opt in a cached book whose build starts no artwork or data request.
  final bool Function(int index)? canDeferBuild;
  final ScrollController? controller;
  final double? coverRatio;
  final Widget? header, footer;

  static const _padding = EdgeInsets.fromLTRB(
    Space.shelfMargin,
    Space.shelfMargin,
    Space.shelfMargin,
    Space.md,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context);
      final effective =
          scaler.scale(14) > 20 || (coverRatio != null && box.maxWidth < 200)
          ? ShelfLayout.list
          : layout;
      final grid = effective == ShelfLayout.list
          ? null
          : _grid(box.maxWidth, scaler);
      final canDefer =
          grid != null &&
              header == null &&
              grid.crossAxisCount > 1 &&
              !MediaQuery.accessibleNavigationOf(context) &&
              !MediaQuery.disableAnimationsOf(context)
          ? canDeferBuild
          : null;
      final children = SliverChildBuilderDelegate((context, index) {
        final book = itemBuilder(context, index, effective);
        if (grid == null ||
            canDefer == null ||
            index % grid.crossAxisCount == 0) {
          return book;
        }
        final position = Scrollable.of(context).position;
        final height = grid.mainAxisExtent!;
        final rowTop =
            _padding.top +
            index ~/ grid.crossAxisCount * (height + grid.mainAxisSpacing);
        bool offscreen() =>
            position.hasViewportDimension &&
            (rowTop - position.pixels >
                    position.viewportDimension + Space.shelfRow ||
                rowTop + height - position.pixels < -Space.shelfRow);

        final defer =
            position.isScrollingNotifier.value &&
            offscreen() &&
            canDefer(index);
        return _GridBook(
          key: ValueKey(book.key ?? index),
          defer: defer,
          waitAgain: defer && grid.crossAxisCount == 3 && index % 3 == 2
              ? offscreen
              : null,
          child: book,
        );
      }, childCount: itemCount);
      return CustomScrollView(
        controller: controller,
        scrollCacheExtent: const ScrollCacheExtent.pixels(640),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          if (grid == null)
            SliverList(delegate: children)
          else
            SliverPadding(
              padding: _padding,
              sliver: SliverGrid(gridDelegate: grid, delegate: children),
            ),
          if (footer != null) SliverToBoxAdapter(child: footer),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 24),
          ),
        ],
      );
    },
  );

  SliverGridDelegateWithFixedCrossAxisCount _grid(
    double available,
    TextScaler scaler,
  ) {
    const spacing = Space.shelfGap;
    final area = math.max(1.0, available - 2 * Space.shelfMargin);
    final ratio =
        coverRatio ??
        (layout == ShelfLayout.compact
            ? Space.compactCoverRatio
            : Space.coverRatio);
    var count = Space.gridColumns(available, columns);
    if (coverRatio != null) {
      // Wide covers need room for the shortcut and caption as well as art.
      final minimum = layout == ShelfLayout.comfortable
          ? Space.target
          : Space.target + scaler.scale(60);
      final fit = ((area + spacing) / (minimum / ratio + spacing)).floor();
      count = fit.clamp(1, count);
    }
    final width = (area - (count - 1) * spacing) / count;
    final caption = layout == ShelfLayout.comfortable
        ? 10 + scaler.scale(56)
        : 0;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: count,
      mainAxisSpacing: Space.shelfRow,
      crossAxisSpacing: spacing,
      mainAxisExtent: width * ratio + caption,
    );
  }
}

/// Keep the first card immediate and stagger cached siblings in their slots.
/// Only the last of three columns may wait a second frame.
/// A card already on screen never reverts to a placeholder.
class _GridBook extends StatefulWidget {
  const _GridBook({
    super.key,
    required this.defer,
    required this.waitAgain,
    required this.child,
  });
  final bool defer;
  final bool Function()? waitAgain;
  final Widget child;

  @override
  State<_GridBook> createState() => _GridBookState();
}

class _GridBookState extends State<_GridBook> {
  late int _remaining;

  @override
  void initState() {
    super.initState();
    _remaining = widget.defer ? (widget.waitAgain == null ? 1 : 2) : 0;
    if (_remaining > 0) WidgetsBinding.instance.scheduleFrameCallback(_advance);
  }

  @override
  void didUpdateWidget(_GridBook oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.defer) _remaining = 0;
  }

  void _advance(Duration _) {
    if (!mounted || _remaining == 0) return;
    setState(() => _remaining--);
    if (_remaining > 0) WidgetsBinding.instance.scheduleFrameCallback(_advance);
  }

  @override
  Widget build(BuildContext context) {
    // A jump can expose an existing cache slot without rebuilding its sliver
    // delegate. Recheck after the scroll animation callbacks, before paint.
    if (_remaining == 0 ||
        (_remaining == 1 && widget.waitAgain?.call() == false)) {
      return widget.child;
    }
    return const SizedBox.shrink();
  }
}
