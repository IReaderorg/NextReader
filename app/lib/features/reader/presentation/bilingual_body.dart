part of 'reader_page.dart';

class _SideBySideBilingualBody extends StatelessWidget {
  const _SideBySideBilingualBody({
    required this.rows,
    required this.onAction,
    required this.settings,
    required this.onTranslate,
    required this.onQuote,
  });

  final BilingualRows rows;
  final ValueChanged<ReadingAction> onAction;
  final ValueChanged<String> onTranslate;
  final ValueChanged<String> onQuote;
  final ReadingPreferences settings;

  Widget _menu(
    BuildContext context,
    EditableTextState state,
    String text, {
    required bool whole,
  }) {
    final selection = state.textEditingValue.selection;
    if (!settings.readerOptions.selectable ||
        state.textEditingValue.text != text ||
        !validRange(text, selection.start, selection.end)) {
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: state,
      );
    }
    final selected = selection.textInside(text);
    final trimmed = selected.trim();
    final translate = settings.readerOptions.paragraphTranslation;
    final paragraph = translate && whole && text.length <= 4096
        ? text.trim()
        : null;
    ContextMenuButtonItem action(
      String label,
      String passage, {
      bool quote = false,
    }) => ContextMenuButtonItem(
      label: label,
      onPressed: () {
        if (!state.mounted ||
            ModalRoute.isCurrentOf(state.context) != true ||
            !settings.readerOptions.selectable ||
            (!quote && !settings.readerOptions.paragraphTranslation) ||
            state.textEditingValue.selection != selection ||
            state.textEditingValue.text != text) {
          return;
        }
        state.hideToolbar();
        if (quote) {
          onQuote(passage);
        } else {
          onTranslate(passage);
        }
      },
    );
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ...state.contextMenuButtonItems,
        if (trimmed.isNotEmpty)
          action(context.l10n.quoteCreate, selected, quote: true),
        if (translate && trimmed.isNotEmpty)
          action(context.l10n.translate, selected),
        if (paragraph != null && paragraph.isNotEmpty && trimmed != paragraph)
          action(context.l10n.readingFlowTranslateParagraph, paragraph),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => _render(context, null);

  Widget page(BuildContext context, BilingualPage page) =>
      _render(context, page);

  Widget _render(BuildContext context, BilingualPage? window) {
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
    final edge = BorderSide(color: dividerColor, width: 2);
    final selectable = settings.readerOptions.selectable;
    final size = MediaQuery.textScalerOf(context)
        .scale(baseStyle.fontSize ?? 16);
    final labels = context.l10n;
    final captionStyle = Theme.of(context).textTheme.labelMedium
        ?.copyWith(color: baseStyle.color, shadows: baseStyle.shadows);
    Widget cell(
      String paragraph, {
      required bool original,
      required bool stacked,
      required bool first,
      required TextRange? range,
    }) {
      final direction = ChapterBody(text: paragraph).directionOf(context);
      final whole =
          range == null || range.start == 0 && range.end == paragraph.length;
      final text = range?.textInside(paragraph) ?? paragraph;
      final mark = stacked && !original;
      final label = original ? labels.readingFlowOriginal : labels.translated;
      final prose = selectable
          ? SelectableText(
              text,
              style: baseStyle,
              textDirection: direction,
              textAlign: align,
              contextMenuBuilder: (context, state) =>
                  _menu(context, state, text, whole: whole),
            )
          : Text(
              text,
              style: baseStyle,
              textDirection: direction,
              textAlign: align,
            );
      return Semantics(
        container: true,
        label: label,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: mark
                ? (direction == TextDirection.rtl
                      ? Border(right: edge)
                      : Border(left: edge))
                : null,
          ),
          child: Padding(
            padding: mark
                ? const EdgeInsetsDirectional.only(start: Space.md)
                      .resolve(direction)
                : EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Keep captions outside selectable text. Wide columns only
                // need a heading once, stacked passages need their own label.
                if (first || stacked)
                  ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: Space.xs),
                      child: Text(
                        label,
                        style: captionStyle,
                        textAlign: direction == TextDirection.rtl
                            ? TextAlign.right
                            : TextAlign.left,
                      ),
                    ),
                  ),
                prose,
              ],
            ),
          ),
        ),
      );
    }

    // Paged rows are built in order. A full-width unpaired passage doesn't
    // label the two columns which may follow on the same page.
    var columnsLabelled = false;
    Widget row(int index, double? groupWidth) {
      final pair = rows[index];
      final first = index == (window?.start ?? 0);
      final unpaired = pair.original.isEmpty || pair.translated.isEmpty;
      final caption = window == null ? first : !columnsLabelled;
      if (window != null && !unpaired) columnsLabelled = true;

      Widget cells(double width) {
        final column = (width - Space.lg) / 2;
        // An absent counterpart can use the full line. A collapsed
        // range on a continuation page still owns its original column.
        final stacked = unpaired || (window?.stacked ?? column < size * 10);
        Widget? side(bool original) {
          final text = original ? pair.original : pair.translated;
          final range = original ? window?.original : window?.translated;
          final empty = text.isEmpty || range?.isCollapsed == true;
          // Only a stack can omit a finished side. In a spread its empty
          // slot keeps the other language in its original column in RTL too.
          if (empty && stacked) return null;
          return SizedBox(
            key: ValueKey(original),
            width: stacked ? width : column,
            child: empty
                ? null
                : cell(
                    text,
                    original: original,
                    stacked: stacked,
                    first: caption,
                    range: range,
                  ),
          );
        }

        return Stack(
          children: [
            Wrap(
              spacing: Space.lg,
              runSpacing: Space.sm,
              children: [
                for (final original in const [true, false]) ?side(original),
              ],
            ),
            if (!stacked)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: ColoredBox(
                      color: dividerColor,
                      child: const SizedBox(width: 1, height: double.infinity),
                    ),
                  ),
                ),
              ),
          ],
        );
      }

      final content = Padding(
        padding: EdgeInsets.only(top: first ? 0 : settings.paragraphSpace),
        child: groupWidth == null
            ? LayoutBuilder(builder: (_, box) => cells(box.maxWidth))
            : cells(groupWidth),
      );
      return KeyedSubtree(
        key: ValueKey((rows, index, window?.original, window?.translated)),
        child: window != null
            ? content
            : ReaderTouchSurface(
                options: settings.readerOptions,
                onAction: onAction,
                child: content,
              ),
      );
    }

    // A page or a small chapter stretches every row to the same width.
    // Keep long slivers lazy without a scroll-dependent sliver builder.
    Widget group(BuildContext context, BoxConstraints box) {
      columnsLabelled = false;
      final end = window?.end ?? rows.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = window?.start ?? 0; i < end; i++)
            if (window == null)
              IndexedSemantics(index: i, child: row(i, box.maxWidth))
            else
              row(i, box.maxWidth),
        ],
      );
    }

    if (window != null) return LayoutBuilder(builder: group);
    const key = Key('reader-bilingual-side-by-side');
    // Give small chapters an exact scroll range on the first frame, even
    // when the first row is much shorter than the translated final row.
    if (rows.length <= 8 &&
        rows.original.length + rows.translated.length <= 4096) {
      return SliverToBoxAdapter(
        key: key,
        child: LayoutBuilder(builder: group),
      );
    }
    return SliverList(
      key: key,
      delegate: _BilingualRowsDelegate(
        (_, index) => row(index, null),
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
