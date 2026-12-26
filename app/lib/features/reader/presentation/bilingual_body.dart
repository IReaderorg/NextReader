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

  Widget _menu(BuildContext context, EditableTextState state, String text) {
    final selection = state.textEditingValue.selection;
    if (!settings.readerOptions.paragraphTranslation ||
        !selection.isValid ||
        selection.isCollapsed ||
        selection.end > text.length) {
      return AdaptiveTextSelectionToolbar.editableText(editableTextState: state);
    }
    final selected = selection.textInside(text);
    final trimmed = selected.trim();
    final paragraph = text.length <= 4096 ? text.trim() : null;
    ContextMenuButtonItem translate(String label, String passage) =>
        ContextMenuButtonItem(
          label: label,
          onPressed: () {
            if (!state.mounted ||
                !settings.readerOptions.selectable ||
                !settings.readerOptions.paragraphTranslation ||
                state.textEditingValue.selection != selection ||
                state.textEditingValue.text != text) {
              return;
            }
            state.hideToolbar();
            onTranslate(passage);
          },
        );
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ...state.contextMenuButtonItems,
        if (trimmed.isNotEmpty) translate(context.l10n.translate, selected),
        if (paragraph != null && paragraph.isNotEmpty && trimmed != paragraph)
          translate(context.l10n.readingFlowTranslateParagraph, paragraph),
      ],
    );
  }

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
    final size = MediaQuery.textScalerOf(context).scale(baseStyle.fontSize ?? 16);
    final labels = context.l10n;
    Widget cell(String text, {required bool original, required bool stacked}) {
      final direction = ChapterBody(text: text).directionOf(context);
      final mark = stacked && !original;
      return Semantics(
        container: true,
        label: original ? labels.readingFlowOriginal : labels.translated,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: mark
                ? BorderDirectional(
                    start: BorderSide(color: dividerColor, width: 2),
                  )
                : null,
          ),
          child: Padding(
            padding: EdgeInsetsDirectional.only(start: mark ? Space.md : 0),
            child: selectable
                ? SelectableText(
                    text,
                    style: baseStyle,
                    textDirection: direction,
                    textAlign: align,
                    contextMenuBuilder: (context, state) =>
                        _menu(context, state, text),
                  )
                : Text(
                    text,
                    style: baseStyle,
                    textDirection: direction,
                    textAlign: align,
                  ),
          ),
        ),
      );
    }

    Widget row(BuildContext context, int index) {
      final pair = rows[index];
      return KeyedSubtree(
        key: ValueKey((rows, index)),
        child: ReaderTouchSurface(
          options: settings.readerOptions,
          onAction: onAction,
          child: Padding(
            padding: EdgeInsets.only(
              top: index == 0 ? 0 : settings.paragraphSpace,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final column = (width - Space.lg) / 2;
                final stacked = column < size * 10 ||
                    pair.original.isEmpty || pair.translated.isEmpty;
                // Keep both editors in place as the viewport changes. The
                // wrap follows UI direction, each text follows its own script.
                return Stack(
                  children: [
                    Wrap(
                      spacing: Space.lg,
                      runSpacing: Space.sm,
                      children: [
                        for (final original in const [true, false])
                          if ((original ? pair.original : pair.translated).isNotEmpty)
                            SizedBox(
                              key: ValueKey(original),
                              width: stacked ? width : column,
                              child: cell(
                                original ? pair.original : pair.translated,
                                original: original,
                                stacked: stacked,
                              ),
                            ),
                      ],
                    ),
                    if (!stacked)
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
                );
              },
            ),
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
