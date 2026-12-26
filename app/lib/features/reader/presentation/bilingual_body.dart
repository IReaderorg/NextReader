part of 'reader_page.dart';

class _SideBySideBilingualBody extends StatelessWidget {
  const _SideBySideBilingualBody({
    required this.rows,
    required this.onAction,
    required this.settings,
    required this.onTranslate,
  });

  final BilingualRows rows;
  final ValueChanged<ReadingAction> onAction;
  final ValueChanged<String> onTranslate;
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) {
    final baseStyle = settings.withReaderShadow(
      DefaultTextStyle.of(context).style.merge(settings.prose),
    );
    final align = switch (settings.readerOptions.alignment) {
      ProseAlignment.left => TextAlign.left,
      ProseAlignment.center => TextAlign.center,
      ProseAlignment.right => TextAlign.right,
      ProseAlignment.justify => TextAlign.justify,
    };
    final dividerColor = Theme.of(context).colorScheme.outlineVariant;
    final selectable = settings.readerOptions.selectable;
    Widget cell(String text) => selectable
        ? SelectableText(
            text,
            style: baseStyle,
            textAlign: align,
            contextMenuBuilder: (menuContext, state) {
              final selection = state.textEditingValue.selection;
              if (!settings.readerOptions.paragraphTranslation ||
                  !selection.isValid ||
                  selection.isCollapsed ||
                  selection.end > text.length) {
                return AdaptiveTextSelectionToolbar.editableText(
                  editableTextState: state,
                );
              }
              return AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: [
                  ...state.contextMenuButtonItems,
                  ContextMenuButtonItem(
                    label: menuContext.l10n.translate,
                    onPressed: () {
                      state.hideToolbar();
                      onTranslate(
                        (text.length <= 4096
                                ? text
                                : selection.textInside(text))
                            .trim(),
                      );
                    },
                  ),
                ],
              );
            },
          )
        : Text(text, style: baseStyle, textAlign: align);
    Widget row(BuildContext context, int index) {
      final pair = rows[index];
      return ReaderTouchSurface(
        options: settings.readerOptions,
        onAction: onAction,
        child: Padding(
          padding: EdgeInsets.only(
            top: index == 0 ? 0 : settings.paragraphSpace,
          ),
          child: Stack(
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: cell(pair.original)),
                  const SizedBox(width: Space.lg),
                  Expanded(child: cell(pair.translated)),
                ],
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: ColoredBox(
                      color: dividerColor,
                      child: const SizedBox(
                        width: 1,
                        height: double.infinity,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    const key = Key('reader-bilingual-side-by-side');
    // Give small chapters an exact scroll range on the first frame, even
    // when the first row is much shorter than the translated final row.
    if (rows.length <= 8 &&
        rows.original.length + rows.translated.length <= 4096) {
      return SliverToBoxAdapter(
        key: key,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < rows.length; i++)
              IndexedSemantics(index: i, child: row(context, i)),
          ],
        ),
      );
    }
    return SliverList(
      key: key,
      delegate: _BilingualRowsDelegate(
        row,
        childCount: rows.length,
        addAutomaticKeepAlives: selectable,
      ),
    );
  }
}

/// Estimate the remaining rows from the whole laid-out prefix. Sampling
/// only the few visible rows makes the scroll range swing with each long
/// paragraph, especially when one language takes several more lines.
class _BilingualRowsDelegate extends SliverChildBuilderDelegate {
  _BilingualRowsDelegate(
    super.builder, {
    required super.childCount,
    required super.addAutomaticKeepAlives,
  });

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    final count = childCount!;
    if (lastIndex + 1 >= count) return trailingScrollOffset;
    return trailingScrollOffset * count / (lastIndex + 1);
  }
}
