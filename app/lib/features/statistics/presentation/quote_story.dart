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
    colors: [
      start,
      style.story ? end : Color.alphaBlend(end.withValues(alpha: .13), start),
    ],
  );
}

// The gallery keeps IReader's ID-based color families. Pair each ramp with
// readable ink at both ends, independently of the saved export palette.
const _galleryColors = [
  (Color(0xFFFF6B6B), Color(0xFFFFE66D), Colors.black),
  (Color(0xFF5364C3), Color(0xFF764BA2), Colors.white),
  (Color(0xFF11998E), Color(0xFF38EF7D), Colors.black),
  (Color(0xFFA022D0), Color(0xFF8733CC), Colors.white),
  (Color(0xFF2C3E50), Color(0xFF337080), Colors.white),
  (Color(0xFFF093FB), Color(0xFFF5576C), Colors.black),
  (Color(0xFFFA709A), Color(0xFFFEE140), Colors.black),
  (Color(0xFF117171), Color(0xFF330867), Colors.white),
];

Color _galleryInk(String id) => _galleryColors[_galleryIndex(id)].$3;

int _galleryIndex(String id) {
  final digit = id.isEmpty
      ? 0
      : int.tryParse(id[id.length - 1], radix: 16) ?? id.length;
  return digit % _galleryColors.length;
}

LinearGradient _galleryGradient(String id) {
  final (start, end, _) = _galleryColors[_galleryIndex(id)];
  return LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [start, end],
  );
}

class _StoryBrand extends StatelessWidget {
  const _StoryBrand(this.ink, {this.compact = false});
  final Color ink;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.all_inclusive, color: ink, size: compact ? 20 : 28),
          SizedBox(width: compact ? Space.xs : Space.sm),
          Text(
            context.l10n.appHomeTitle,
            style: (compact ? theme.labelMedium : theme.titleMedium)?.copyWith(
              color: ink,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _StoryCard extends StatelessWidget {
  const _StoryCard({required this.card});
  final QuoteCard card;

  @override
  Widget build(BuildContext context) {
    final id = card.galleryId;
    final preview = id != null;
    final ink = id == null ? card.style.palette.$2 : _galleryInk(id);
    final s = context.l10n;
    final textStyle = TextStyle(
      color: ink,
      shadows: !preview && ink == Colors.white
          ? const [Shadow(color: Colors.black87, blurRadius: 4)]
          : null,
    );
    return Material(
      clipBehavior: Clip.antiAlias,
      borderRadius: Space.card,
      elevation: 2,
      child: Ink(
        decoration: BoxDecoration(
          gradient: id == null
              ? _storyGradient(card.style)
              : _galleryGradient(id),
        ),
        child: InkWell(
          onTap: card.onEdit,
          child: Padding(
            padding: EdgeInsets.all(preview ? Space.md : Space.lg),
            child: DefaultTextStyle(
              style: textStyle,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: ExcludeSemantics(
                          child: _StoryBrand(ink, compact: true),
                        ),
                      ),
                      if (card.actions.isNotEmpty)
                        ...card.actions
                      else
                        Icon(
                          Icons.format_quote_rounded,
                          size: 20,
                          color: ink.withValues(alpha: .35),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.xl),
                  Text(
                    preview ? s.statsQuotePreview(card.text) : card.text,
                    maxLines: preview ? 6 : null,
                    overflow: preview ? TextOverflow.ellipsis : null,
                    style: textStyle.copyWith(
                      fontSize: preview ? 14 : 16,
                      fontStyle: FontStyle.italic,
                      height: 1.43,
                    ),
                  ),
                  const SizedBox(height: Space.xl),
                  Text(
                    card.bookTitle,
                    style: textStyle.copyWith(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: preview ? 1 : null,
                    overflow: preview ? TextOverflow.ellipsis : null,
                  ),
                  for (final value in [
                    if (card.author.isNotEmpty) s.statsByAuthor(card.author),
                    if (card.chapterTitle.isNotEmpty) card.chapterTitle,
                  ])
                    Padding(
                      padding: const EdgeInsets.only(top: Space.xs),
                      child: Text(
                        value,
                        style: textStyle.copyWith(fontSize: 12),
                        maxLines: preview ? 1 : null,
                        overflow: preview ? TextOverflow.ellipsis : null,
                      ),
                    ),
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
    required this.pages,
    required this.previewKey,
    required this.onSelected,
    required this.draft,
    required this.busy,
    required this.failed,
    required this.onRetry,
    required this.saved,
    required this.dirty,
    required this.warning,
    required this.onMove,
    required this.onEditQuote,
    required this.onEditBook,
    required this.onEditAuthor,
    required this.onEditChapter,
    required this.onSave,
    required this.onSaveExport,
    required this.onShare,
  });

  final PageController pages;
  final Key previewKey;
  final SavedQuote draft;
  final bool busy, failed, dirty, saved;
  final Widget? warning;
  final ValueChanged<int> onMove, onSelected;
  final VoidCallback onEditQuote, onEditBook, onEditAuthor, onEditChapter;
  final VoidCallback? onSave, onSaveExport, onShare;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final ink = draft.style.palette.$2;
    final index = _storyStyles.indexOf(draft.style);
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        ReadingScope.maybeOf(context)?.reduceMotion == true;
    final toolbar = _toolbar(context, ink);
    final controls = _controls(context, ink, index);
    final pagesView = Stack(
      // Keep the selected page when an error or a resize moves the carousel
      // between the full-height column and the scrollable editor.
      key: previewKey,
      fit: StackFit.expand,
      children: [
        PageView.builder(
          key: const ValueKey('quote-styles'),
          controller: pages,
          itemCount: _storyStyles.length,
          physics: busy || reduced
              ? const NeverScrollableScrollPhysics()
              : null,
          onPageChanged: onSelected,
          itemBuilder: (context, i) =>
              _preview(context, _storyStyles[i].palette.$2),
        ),
        if (index > 0) _arrow(context, index, -1),
        if (index < _storyStyles.length - 1) _arrow(context, index, 1),
      ],
    );
    return StatisticsDraftGuard<bool>(
      dirty: dirty,
      busy: busy,
      savedResult: saved ? true : null,
      child: Scaffold(
        body: DecoratedBox(
          decoration: BoxDecoration(gradient: _storyGradient(draft.style)),
          child: SafeArea(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragEnd: !reduced || busy
                  ? null
                  : (details) {
                      final speed = details.primaryVelocity ?? 0;
                      if (speed.abs() < 80) return;
                      final rtl =
                          Directionality.of(context) == TextDirection.rtl;
                      onMove(index + ((speed < 0) != rtl ? 1 : -1));
                    },
              child: LayoutBuilder(
                builder: (context, box) {
                  final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
                  if (warning != null ||
                      failed ||
                      box.maxHeight < 460 * scale ||
                      box.maxWidth < 310 * scale) {
                    // Short landscapes and large text need room for wrapped
                    // controls. Keep the entire arrangement reachable.
                    return SingleChildScrollView(
                      child: Column(
                        children: [
                          toolbar,
                          SizedBox(height: 400 * scale, child: pagesView),
                          controls,
                        ],
                      ),
                    );
                  }
                  return Column(
                    children: [
                      toolbar,
                      Expanded(child: pagesView),
                      controls,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context, Color ink) {
    final s = context.l10n;
    final button = FilledButton.styleFrom(
      backgroundColor: Colors.black54,
      foregroundColor: Colors.white,
      disabledBackgroundColor: Colors.white.withValues(alpha: .24),
      disabledForegroundColor: ink.withValues(alpha: .64),
      padding: const EdgeInsets.symmetric(horizontal: Space.md),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        Space.lg,
        Space.lg,
        Space.sm,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton.filled(
                tooltip: s.close,
                style: IconButton.styleFrom(
                  backgroundColor: Colors.black54,
                  foregroundColor: Colors.white,
                ),
                onPressed: busy
                    ? null
                    : () => Navigator.maybePop(context, false),
                icon: const Icon(Icons.close),
              ),
              Wrap(
                spacing: Space.xs,
                children: [
                  FilledButton.icon(
                    style: button,
                    icon: const Icon(Icons.share_outlined, size: 18),
                    onPressed: onShare,
                    label: Text(s.share),
                  ),
                  FilledButton.icon(
                    key: const ValueKey('quote-save'),
                    style: button,
                    icon: const Icon(Icons.check_rounded, size: 18),
                    onPressed: onSave,
                    label: Text(s.save),
                  ),
                  PopupMenuButton<VoidCallback>(
                    enabled: !busy,
                    tooltip: s.moreOptions,
                    icon: Icon(Icons.more_vert, color: ink),
                    onSelected: (action) => action(),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: onEditChapter,
                        child: Text(s.quoteChapter),
                      ),
                      PopupMenuItem(
                        enabled: onSaveExport != null,
                        value: onSaveExport,
                        child: Text(s.statsSaveExport),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          if (busy && ModalRoute.isCurrentOf(context) != false)
            const LoadingBar(),
          ?warning,
          if (failed)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(s.quoteSaveFailed),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TextButton.icon(
                          onPressed: onRetry,
                          icon: const Icon(Icons.refresh),
                          label: Text(s.retry),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _arrow(BuildContext context, int index, int delta) {
    final labels = MaterialLocalizations.of(context);
    return Align(
      alignment: delta < 0
          ? AlignmentDirectional.centerStart
          : AlignmentDirectional.centerEnd,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.md),
        child: IconButton.filled(
          tooltip: delta < 0
              ? labels.previousPageTooltip
              : labels.nextPageTooltip,
          style: IconButton.styleFrom(
            backgroundColor: Colors.black54,
            foregroundColor: Colors.white,
            minimumSize: const Size.square(Space.target),
          ),
          onPressed: busy ? null : () => onMove(index + delta),
          icon: Icon(
            delta < 0
                ? Icons.chevron_left_rounded
                : Icons.chevron_right_rounded,
          ),
        ),
      ),
    );
  }

  Widget _preview(BuildContext context, Color ink) {
    final s = context.l10n;
    final text = TextStyle(
      color: ink,
      shadows: ink == Colors.white
          ? const [Shadow(color: Colors.black87, blurRadius: 5)]
          : null,
    );
    final quote = draft.text.trim().isEmpty ? s.statsTapQuote : draft.text;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.target + Space.lg,
                  vertical: Space.lg,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _StoryBrand(ink),
                    const SizedBox(height: Space.xl),
                    Icon(
                      Icons.format_quote_rounded,
                      size: 48,
                      color: ink.withValues(alpha: .38),
                    ),
                    const SizedBox(height: Space.lg),
                    Semantics(
                      label: s.quoteEdit,
                      button: true,
                      enabled: !busy,
                      child: InkWell(
                        onTap: busy ? null : onEditQuote,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: Space.lg,
                          ),
                          child: Text(
                            s.statsQuotePreview(quote),
                            textAlign: TextAlign.center,
                            style: text.copyWith(
                              fontSize: 28,
                              height: 1.43,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: Space.xl),
                    TextButton.icon(
                      onPressed: busy ? null : onEditBook,
                      icon: Icon(Icons.bookmark, size: 18, color: ink),
                      label: Text(
                        draft.bookTitle.trim().isEmpty
                            ? s.bookTitle
                            : draft.bookTitle,
                        textAlign: TextAlign.center,
                        style: text.copyWith(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: busy ? null : onEditAuthor,
                      child: Text(
                        s.statsByAuthor(
                          draft.author.trim().isEmpty ? s.author : draft.author,
                        ),
                        textAlign: TextAlign.center,
                        style: text.copyWith(fontSize: 16),
                      ),
                    ),
                    TextButton(
                      onPressed: busy ? null : onEditChapter,
                      child: Text(
                        draft.chapterTitle.isEmpty
                            ? s.quoteChapter
                            : draft.chapterTitle,
                        textAlign: TextAlign.center,
                        style: text,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, Color ink, int index) {
    final s = context.l10n;
    Widget edit(String key, IconData icon, String label, VoidCallback action) =>
        FilledButton.icon(
          key: ValueKey('edit-quote-$key'),
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Space.sm),
            ),
            backgroundColor: Colors.black.withValues(alpha: .67),
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
          ),
          onPressed: busy ? null : action,
          icon: Icon(icon, size: 16),
          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.md,
        Space.xs,
        Space.md,
        Space.md,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: Space.sm,
            alignment: WrapAlignment.center,
            children: [
              edit('text', Icons.edit_outlined, s.statsQuote, onEditQuote),
              edit(
                'book',
                Icons.menu_book_outlined,
                draft.bookTitle.trim().isEmpty ? s.statsBook : draft.bookTitle,
                onEditBook,
              ),
              edit(
                'author',
                Icons.person_outline,
                draft.author.trim().isEmpty ? s.author : draft.author,
                onEditAuthor,
              ),
            ],
          ),
          const SizedBox(height: Space.md),
          ExcludeSemantics(
            child: Wrap(
              spacing: 5,
              runSpacing: Space.xs,
              alignment: WrapAlignment.center,
              children: [
                for (var i = 0; i < _storyStyles.length; i++)
                  Container(
                    width: i == index ? 20 : 6,
                    height: 6,
                    decoration: BoxDecoration(
                      borderRadius: Space.pill,
                      color: i == index ? ink : ink.withValues(alpha: .4),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: Space.xs),
          Semantics(
            liveRegion: true,
            child: PopupMenuButton<int>(
              key: const ValueKey('quote-style'),
              enabled: !busy,
              initialValue: index,
              onSelected: onMove,
              itemBuilder: (_) => [
                for (final (i, style) in _storyStyles.indexed)
                  PopupMenuItem(
                    value: i,
                    child: Text(
                      style.story
                          ? style.label(s)
                          : s.statsClassicStyle(style.label(s)),
                    ),
                  ),
              ],
              child: Chip(
                shape: const StadiumBorder(),
                side: BorderSide.none,
                backgroundColor: Colors.black.withValues(alpha: .67),
                label: Text(
                  draft.style.label(s),
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
