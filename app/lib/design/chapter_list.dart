import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';

/// Place the requested row at the center sliver's origin. Flutter can then
/// build outward in both directions without measuring every preceding row.
class ChapterList extends StatelessWidget {
  const ChapterList({
    super.key,
    required this.controller,
    this.header,
    required this.count,
    this.anchor,
    this.anchorPosition = .3,
    this.shrinkWrap = false,
    this.physics,
    this.endPadding = 0,
    this.padding = const EdgeInsets.symmetric(horizontal: Space.lg),
    required this.row,
  }) : assert(anchorPosition >= 0 && anchorPosition <= 1),
       assert(count >= 0);

  final ScrollController controller;
  final Widget? header;
  final double anchorPosition;
  final bool shrinkWrap;
  final ScrollPhysics? physics;
  final double endPadding;
  final EdgeInsetsGeometry padding;
  final int count;
  final int? anchor;
  final IndexedWidgetBuilder row;

  @override
  Widget build(BuildContext context) {
    const center = ValueKey('chapter-anchor');
    final anchored = anchor != null && anchor! >= 0 && anchor! < count;
    final start = anchored ? anchor! : 0;

    Widget item(BuildContext context, int position) =>
        IndexedSemantics(index: position, child: row(context, position));

    return Padding(
      padding: padding,
      child: CustomScrollView(
        controller: controller,
        shrinkWrap: shrinkWrap && !anchored,
        physics: physics,
        semanticChildCount: count,
        center: anchored ? center : null,
        anchor: anchored ? anchorPosition : 0,
        slivers: [
          if (header != null) SliverToBoxAdapter(child: header),
          if (start > 0)
            SliverList.builder(
              itemCount: start,
              addSemanticIndexes: false,
              itemBuilder: (context, i) => item(context, start - i - 1),
            ),
          SliverList.builder(
            key: center,
            itemCount: count - start,
            addSemanticIndexes: false,
            itemBuilder: (context, i) => item(context, start + i),
          ),
          if (endPadding > 0)
            SliverPadding(padding: EdgeInsets.only(bottom: endPadding)),
        ],
      ),
    );
  }
}
