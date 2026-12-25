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
    this.footer,
  });
  final ShelfLayout layout;
  final int columns;
  final int itemCount;
  final Widget Function(BuildContext, int, ShelfLayout) itemBuilder;

  /// Only opt in a cached book whose build starts no artwork or data request.
  final bool Function(int index)? canDeferBuild;
  final ScrollController? controller;
  final Widget? footer;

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
      final effective = scaler.scale(14) > 20 ? ShelfLayout.list : layout;
      final grid = effective == ShelfLayout.list
          ? null
          : _grid(box.maxWidth, scaler);
      final split =
          grid != null &&
          grid.crossAxisCount > 1 &&
          !MediaQuery.accessibleNavigationOf(context) &&
          !MediaQuery.disableAnimationsOf(context);
      final children = SliverChildBuilderDelegate((context, index) {
        final book = itemBuilder(context, index, effective);
        final canDefer = canDeferBuild;
        if (grid == null ||
            canDefer == null ||
            index % grid.crossAxisCount == 0) {
          return book;
        }
        var offscreen = false;
        if (split) {
          final position = Scrollable.of(context).position;
          if (position.isScrollingNotifier.value &&
              position.hasViewportDimension) {
            final height = grid.mainAxisExtent!;
            final top =
                _padding.top +
                index ~/ grid.crossAxisCount * (height + grid.mainAxisSpacing) -
                position.pixels;
            offscreen =
                top > position.viewportDimension + Space.shelfRow ||
                top + height < -Space.shelfRow;
          }
        }
        return _GridBook(
          key: ValueKey(book.key ?? index),
          defer: offscreen && canDefer(index),
          child: book,
        );
      }, childCount: itemCount);
      return CustomScrollView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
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
    final count = Space.gridColumns(available, columns);
    final ratio = layout == ShelfLayout.compact
        ? Space.compactCoverRatio
        : Space.coverRatio;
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

/// Keep the first card of each row immediate. Fully offscreen siblings may
/// mount on the next frame, keeping their exact grid slots.
/// A card already on screen never reverts to a placeholder.
class _GridBook extends StatefulWidget {
  const _GridBook({super.key, required this.defer, required this.child});
  final bool defer;
  final Widget child;

  @override
  State<_GridBook> createState() => _GridBookState();
}

class _GridBookState extends State<_GridBook> {
  late bool _waiting;

  @override
  void initState() {
    super.initState();
    _waiting = widget.defer;
    if (_waiting) {
      WidgetsBinding.instance.scheduleFrameCallback((_) {
        if (mounted) setState(() => _waiting = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) =>
      _waiting && widget.defer ? const SizedBox.shrink() : widget.child;
}
