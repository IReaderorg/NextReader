part of 'quotes_page.dart';

// Keep the IReader carousel order independent of the legacy wire ordinals.
final _storyStyles = [
  ...QuoteStyle.values.where((style) => style.story),
  ...QuoteStyle.values.where((style) => !style.story),
];

LinearGradient _storyGradient(QuoteStyle style) {
  final (start, _, end) = style.palette;
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [start, style.story ? end : Color.alphaBlend(end.withValues(alpha: .13), start)],
  );
}

class _StoryBrand extends StatelessWidget {
  const _StoryBrand(this.ink);
  final Color ink;
  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: AlignmentDirectional.centerStart,
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.all_inclusive, color: ink, size: 20),
      const SizedBox(width: Space.xs),
      Text(context.l10n.appHomeTitle, style: TextStyle(color: ink, fontWeight: FontWeight.bold)),
    ]),
  );
}

class _StoryCard extends StatelessWidget {
  const _StoryCard({required this.card});
  final QuoteCard card;

  @override
  Widget build(BuildContext context) {
    final ink = card.style.palette.$2;
    final preview = card.onEdit != null;
    final textStyle = TextStyle(
      color: ink,
      shadows: ink == Colors.white
          ? const [Shadow(color: Colors.black87, blurRadius: 4)]
          : null,
    );
    return Material(
      clipBehavior: Clip.antiAlias,
      borderRadius: Space.card,
      elevation: 2,
      child: Ink(
        decoration: BoxDecoration(gradient: _storyGradient(card.style)),
        child: InkWell(
          onTap: card.onEdit,
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: DefaultTextStyle(
              style: textStyle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(child: _StoryBrand(ink)),
                    ...card.actions,
                    if (!preview) Icon(Icons.format_quote_rounded, color: ink),
                  ]),
                  const SizedBox(height: Space.md),
                  Text(
                    card.text,
                    maxLines: preview ? 6 : null,
                    overflow: preview ? TextOverflow.ellipsis : null,
                    style: textStyle.copyWith(fontSize: 16, fontStyle: FontStyle.italic, height: 1.5),
                  ),
                  const SizedBox(height: Space.xl),
                  Text(card.bookTitle, style: textStyle.copyWith(fontWeight: FontWeight.bold),
                      maxLines: preview ? 1 : null, overflow: preview ? TextOverflow.ellipsis : null),
                  if (card.author.isNotEmpty)
                    Text(context.l10n.statsByAuthor(card.author), style: textStyle.copyWith(fontSize: 12),
                        maxLines: preview ? 1 : null, overflow: preview ? TextOverflow.ellipsis : null),
                  if (card.chapterTitle.isNotEmpty)
                    Text(card.chapterTitle, style: textStyle.copyWith(fontSize: 12),
                        maxLines: preview ? 1 : null, overflow: preview ? TextOverflow.ellipsis : null),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _QuoteStoryEditor extends StatelessWidget {
  const _QuoteStoryEditor({
    required this.draft,
    required this.busy,
    required this.failed,
    required this.onMove,
    required this.onEditQuote,
    required this.onEditBook,
    required this.onEditAuthor,
    required this.onEditChapter,
    required this.onSave,
    required this.onSaveExport,
    required this.onShare,
  });

  final SavedQuote draft;
  final bool busy, failed;
  final ValueChanged<int> onMove;
  final VoidCallback onEditQuote, onEditBook, onEditAuthor, onEditChapter;
  final VoidCallback? onSave, onSaveExport, onShare;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final labels = MaterialLocalizations.of(context);
    final ink = draft.style.palette.$2;
    final index = _storyStyles.indexOf(draft.style);
    final text = TextStyle(
      color: ink,
      shadows: ink == Colors.white
          ? const [Shadow(color: Colors.black87, blurRadius: 5)]
          : null,
    );
    final button = FilledButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: .67),
      foregroundColor: Colors.white,
      disabledBackgroundColor: Colors.black.withValues(alpha: .22),
      disabledForegroundColor: Colors.white70,
      padding: const EdgeInsets.symmetric(horizontal: Space.md),
    );
    Widget arrow(int delta) => IconButton.filled(
      tooltip: delta < 0 ? labels.previousPageTooltip : labels.nextPageTooltip,
      style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
      onPressed: busy ? null : () => onMove(delta),
      icon: Icon(delta < 0 ? Icons.chevron_left_rounded : Icons.chevron_right_rounded),
    );
    Widget edit(IconData icon, String label, VoidCallback action) => FilledButton.icon(
      style: button,
      onPressed: busy ? null : action,
      icon: Icon(icon, size: 16),
      label: Text(label),
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        body: DecoratedBox(
          decoration: BoxDecoration(gradient: _storyGradient(draft.style)),
          child: SafeArea(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragEnd: (details) {
                final speed = details.primaryVelocity ?? 0;
                if (busy || speed.abs() < 80) return;
                onMove((speed < 0) != (Directionality.of(context) == TextDirection.rtl) ? 1 : -1);
              },
              child: LayoutBuilder(builder: (context, constraints) {
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: constraints.maxHeight),
                    child: Padding(
                      padding: const EdgeInsets.all(Space.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              IconButton.filled(
                                tooltip: s.close,
                                style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                                onPressed: busy ? null : () => Navigator.pop(context, false),
                                icon: const Icon(Icons.close),
                              ),
                              Wrap(spacing: Space.xs, children: [
                                FilledButton.icon(
                                  style: button,
                                  icon: const Icon(Icons.share_outlined, size: 18),
                                  onPressed: onShare,
                                  label: Text(s.share),
                                ),
                                FilledButton.icon(
                                  style: button,
                                  icon: const Icon(Icons.check_rounded, size: 18),
                                  onPressed: onSave,
                                  label: Text(s.save),
                                ),
                                PopupMenuButton<VoidCallback>(
                                  enabled: !busy,
                                  icon: Icon(Icons.more_vert, color: ink),
                                  onSelected: (action) => action(),
                                  itemBuilder: (_) => [
                                    PopupMenuItem(value: onEditChapter, child: Text(s.quoteChapter)),
                                    PopupMenuItem(
                                      enabled: onSaveExport != null,
                                      value: onSaveExport,
                                      child: Text(s.statsSaveExport),
                                    ),
                                  ],
                                ),
                              ]),
                            ],
                          ),
                          if (busy) const LinearProgressIndicator(),
                          if (failed)
                            Card(child: Padding(
                              padding: const EdgeInsets.all(Space.md),
                              child: Text(s.quoteSaveFailed),
                            )),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: Space.xl),
                            child: Column(children: [
                              _StoryBrand(ink),
                              const SizedBox(height: Space.lg),
                              Icon(Icons.format_quote_rounded, size: 42, color: ink.withValues(alpha: .54)),
                              const SizedBox(height: Space.xl),
                              Row(children: [
                                arrow(-1),
                                Expanded(
                                  child: InkWell(
                                    onTap: busy ? null : onEditQuote,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(vertical: Space.md),
                                      child: Text(
                                        draft.text.trim().isEmpty ? s.statsTapQuote : draft.text,
                                        textAlign: TextAlign.center,
                                        style: text.copyWith(fontSize: 24, height: 1.4, fontStyle: FontStyle.italic),
                                      ),
                                    ),
                                  ),
                                ),
                                arrow(1),
                              ]),
                              const SizedBox(height: Space.xl),
                              TextButton.icon(
                                onPressed: busy ? null : onEditBook,
                                icon: Icon(Icons.bookmark, size: 18, color: ink),
                                label: Text(draft.bookTitle.trim().isEmpty ? s.bookTitle : draft.bookTitle,
                                    style: text.copyWith(fontWeight: FontWeight.bold)),
                              ),
                              TextButton(
                                onPressed: busy ? null : onEditAuthor,
                                child: Text(s.statsByAuthor(draft.author.trim().isEmpty ? s.author : draft.author),
                                    style: text),
                              ),
                              if (draft.chapterTitle.isNotEmpty)
                                TextButton(
                                  onPressed: busy ? null : onEditChapter,
                                  child: Text(draft.chapterTitle, style: text),
                                ),
                            ]),
                          ),
                          Column(children: [
                            Wrap(
                              spacing: Space.sm,
                              alignment: WrapAlignment.center,
                              children: [
                                edit(Icons.edit_outlined, s.statsQuote, onEditQuote),
                                edit(Icons.menu_book_outlined, s.statsBook, onEditBook),
                                edit(Icons.person_outline, s.author, onEditAuthor),
                              ],
                            ),
                            const SizedBox(height: Space.md),
                            ExcludeSemantics(
                              child: Wrap(spacing: 5, runSpacing: 4, alignment: WrapAlignment.center, children: [
                                for (var i = 0; i < _storyStyles.length; i++)
                                  Container(
                                    width: i == index ? 20 : 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      borderRadius: Space.pill,
                                      color: i == index ? ink : ink.withValues(alpha: .4),
                                    ),
                                  ),
                              ]),
                            ),
                            const SizedBox(height: Space.xs),
                            Semantics(
                              liveRegion: true,
                              child: PopupMenuButton<int>(
                                enabled: !busy,
                                initialValue: index,
                                onSelected: (next) => onMove(next - index),
                                itemBuilder: (_) => [
                                  for (final (i, style) in _storyStyles.indexed)
                                    PopupMenuItem(
                                      value: i,
                                      child: Text(style.story
                                          ? style.label(s)
                                          : s.statsClassicStyle(style.label(s))),
                                    ),
                                ],
                                child: Chip(
                                  backgroundColor: Colors.black.withValues(alpha: .67),
                                  label: Text(draft.style.label(s), style: const TextStyle(color: Colors.white)),
                                ),
                              ),
                            ),
                          ]),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}
