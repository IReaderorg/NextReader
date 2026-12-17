import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

/// Place the requested row at the center sliver's origin. Flutter can then
/// build outward in both directions without measuring every preceding row.
class ChapterList extends StatelessWidget {
  const ChapterList({
    super.key,
    required this.controller,
    required this.header,
    required this.count,
    required this.anchor,
    required this.row,
  });

  final ScrollController controller;
  final Widget header;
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
      padding: const EdgeInsets.symmetric(horizontal: Space.lg),
      child: CustomScrollView(
        controller: controller,
        semanticChildCount: count,
        center: anchored ? center : null,
        anchor: anchored ? .3 : 0,
        slivers: [
          SliverToBoxAdapter(child: header),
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
        ],
      ),
    );
  }
}
