part of 'saved_translations_page.dart';

String _savedTitle(AppStrings s, int index, String title) {
  final chapter = s.savedTranslationChapter(index + 1);
  return title.trim().isEmpty || title == chapter
      ? chapter
      : s.communityPair(chapter, title);
}

String _savedSummary(AppStrings s, String source, String target, int count) {
  String label(String code) {
    if (code == 'auto') return code;
    final name = code == 'zh'
        ? s.readerTranslationChinese
        : AppStrings.localeFor(code) == null ? null : s.languageName(code);
    return name == null ? code : s.communityPair(name, code);
  }
  return s.savedTranslationSummary(label(source), label(target), count);
}

String? _savedTime(BuildContext context, int milliseconds) {
  if (milliseconds <= 0 || milliseconds > 8640000000000000) return null;
  final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  final labels = MaterialLocalizations.of(context);
  return context.l10n.libraryCareSavedAt(
    labels.formatMediumDate(date),
    labels.formatTimeOfDay(
      TimeOfDay.fromDateTime(date),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    ),
  );
}

class _SavedChapterView extends StatefulWidget {
  const _SavedChapterView({
    required this.repository,
    required this.bookId,
    required this.chapterIndex,
    required this.item,
    required this.onChanged,
  });

  final SavedTranslationRepository repository;
  final int bookId, chapterIndex;
  // A completed job has no saved-version token. It opens the current copy.
  final SavedTranslationSummary? item;
  final VoidCallback onChanged;

  @override
  State<_SavedChapterView> createState() => _SavedChapterViewState();
}

class _SavedChapterViewState extends State<_SavedChapterView> {
  late Future<SavedTranslation?> _chapter = _load();

  Future<SavedTranslation?> _load() async {
    final expected = widget.item;
    final saved = await widget.repository.load(
      widget.bookId,
      widget.chapterIndex,
      matching: true,
    );
    if (!mounted) return null;
    if (saved == null ||
        saved.bookId != widget.bookId ||
        saved.chapterIndex != widget.chapterIndex ||
        expected != null && (
          saved.updatedAtMs != expected.updatedAtMs ||
          saved.sourceLang != expected.sourceLang ||
          saved.targetLang != expected.targetLang ||
          saved.title != expected.title ||
          saved.text.length != expected.charCount
        )) {
      widget.onChanged();
      return null;
    }
    return saved;
  }

  Widget _body(BuildContext context, SavedTranslation saved) {
    final s = context.l10n;
    final title = _savedTitle(s, saved.chapterIndex, saved.title);
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        Text(_savedSummary(s, saved.sourceLang, saved.targetLang, saved.text.length)),
        if (_savedTime(context, saved.updatedAtMs) case final stamp?)
          Text(stamp, style: Theme.of(context).textTheme.bodySmall),
        const Divider(),
      ],
    );
    // Keep ordinary chapters selectable as one piece. For large translations
    // use the reader's incremental layout and its bounded page window.
    if (saved.text.length <= 24576) {
      return SingleChildScrollView(
        padding: Space.gutter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            details,
            SelectableText(
              saved.text,
              textDirection: ChapterBody(text: saved.text).directionOf(context),
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: Space.gutter,
      child: LayoutBuilder(
        builder: (_, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight * .3),
              child: SingleChildScrollView(primary: false, child: details),
            ),
            Expanded(child: _SavedPages(text: saved.text)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(s.savedTranslationChapter(widget.chapterIndex + 1))),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: FutureBuilder<SavedTranslation?>(
              future: _chapter,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator();
                }
                if (snapshot.data case final saved?) return _body(context, saved);
                return SingleChildScrollView(
                  child: EmptyPanel(
                    title: s.savedTranslationLoadFailed,
                    message: snapshot.hasError
                        ? s.savedTranslationStorageHint
                        : s.libraryCareSavedUnavailable,
                    action: snapshot.hasError
                        ? TextButton(
                            onPressed: () => setState(() => _chapter = _load()),
                            child: Text(s.retry),
                          )
                        : TextButton(
                            onPressed: () => Navigator.maybePop(context),
                            child: Text(s.savedTranslationChapters),
                          ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _SavedPages extends StatefulWidget {
  const _SavedPages({required this.text});
  final String text;

  @override
  State<_SavedPages> createState() => _SavedPagesState();
}

class _SavedPagesState extends State<_SavedPages> {
  final _pager = GlobalKey<PagedChapterState>();
  final _progress = ValueNotifier<(PageProgress?, double?)>((null, null));
  late final _body = ChapterBody(text: widget.text);

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final labels = MaterialLocalizations.of(context);
    return Column(
      children: [
        Expanded(
          child: PagedChapter(
            key: _pager,
            content: _body,
            initialFraction: 0,
            transitions: false,
            onPartialProgress: (fraction) => _progress.value = (null, fraction),
            onProgress: (progress) => _progress.value = (progress, null),
            // A saved copy has no adjacent chapter to load on overscroll.
            onBoundary: (_) {},
          ),
        ),
        ValueListenableBuilder<(PageProgress?, double?)>(
          valueListenable: _progress,
          builder: (_, value, _) {
            final (progress, partial) = value;
            final fraction = progress?.fraction ?? partial;
            if (fraction == null) {
              // Reserve the same space during reflow so the viewport stays stable.
              return const SizedBox(height: Space.target);
            }
            final position = progress == null
                ? s.readerProgressPercent((fraction * 100).round())
                : s.imageReaderPage(progress.page + 1, progress.count);
            return SizedBox(
              height: Space.target,
              child: Row(
                children: [
                  IconButton(
                    tooltip: labels.previousPageTooltip,
                    onPressed: (progress == null ? fraction > 0 : progress.page > 0)
                        ? () => _pager.currentState?.step(false)
                        : null,
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  if (progress != null && progress.count > 1)
                    Expanded(
                      child: Slider(
                        value: fraction.clamp(0.0, 1.0).toDouble(),
                        onChanged: (value) => _pager.currentState?.seek(value),
                        semanticFormatterCallback: (value) =>
                            s.readerProgressPercent((value * 100).round()),
                      ),
                    ),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        position,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: labels.nextPageTooltip,
                    onPressed: progress == null || progress.page + 1 < progress.count
                        ? () => _pager.currentState?.step(true)
                        : null,
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}
