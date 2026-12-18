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
    this.controller,
    this.footer,
  });
  final ShelfLayout layout;
  final int columns;
  final int itemCount;
  final Widget Function(BuildContext, int, ShelfLayout) itemBuilder;
  final ScrollController? controller;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context);
      final effective = scaler.scale(14) > 20 ? ShelfLayout.list : layout;
      final children = SliverChildBuilderDelegate(
        (context, index) => itemBuilder(context, index, effective),
        childCount: itemCount,
      );
      return CustomScrollView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (effective == ShelfLayout.list)
            SliverList(delegate: children)
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(
                Space.shelfMargin,
                10,
                Space.shelfMargin,
                Space.md,
              ),
              sliver: SliverGrid(
                gridDelegate: _grid(box.maxWidth, scaler),
                delegate: children,
              ),
            ),
          if (footer != null) SliverToBoxAdapter(child: footer),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 24),
          ),
        ],
      );
    },
  );

  SliverGridDelegate _grid(double available, TextScaler scaler) {
    const spacing = Space.shelfGap;
    final area = math.max(1.0, available - 2 * Space.shelfMargin);
    final auto = available < 600
        ? 2
        : ((area + spacing) / (152 + spacing)).floor();
    final count = (columns == 0 ? auto : columns).clamp(
      1,
      math.max(1, ((area + spacing) / (112 + spacing)).floor()),
    );
    final width = (area - (count - 1) * spacing) / count;
    final caption = layout == ShelfLayout.comfortable
        ? 10 + scaler.scale(56)
        : 0;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: count.toInt(),
      mainAxisSpacing: Space.shelfRow,
      crossAxisSpacing: spacing,
      mainAxisExtent: width * Space.coverRatio + caption,
    );
  }
}
