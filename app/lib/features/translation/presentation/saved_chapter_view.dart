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
        : AppStrings.localeFor(code) == null
        ? null
        : s.languageName(code);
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
    required this.current,
    required this.onChanged,
  });

  final SavedTranslationRepository repository;
  final int bookId, chapterIndex;
  // A completed job has no saved-version token. It opens the current copy.
  final SavedTranslationSummary? item;
  final bool Function() current;
  final VoidCallback onChanged;

  @override
  State<_SavedChapterView> createState() => _SavedChapterViewState();
}

class _SavedChapterViewState extends State<_SavedChapterView>
    with WidgetsBindingObserver {
  final _readerFocus = FocusNode();
  final _findField = FocusNode();
  final _pages = GlobalKey<_SavedPagesState>();
  SavedTranslationView? _view;
  SavedTranslation? _saved;
  ChapterFind? _find;
  TextRange? _match;
  bool _loading = false, _failed = false;
  bool _foreground = true, _visible = false, _incognito = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) == true;
    final incognito = ReadingScope.maybeOf(context)?.incognito == true;
    if (!_visible || incognito != _incognito || !widget.current()) _clearFind();
    _incognito = incognito;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground && _find != null) setState(_clearFind);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clearFind();
    _readerFocus.dispose();
    _findField.dispose();
    super.dispose();
  }

  Future<SavedTranslation?> _read() async {
    if (widget.repository case final SavedTextSearch owner) {
      try {
        final view = await owner.openSavedView(
          widget.bookId,
          widget.chapterIndex,
        );
        if (mounted && widget.current()) _view = view;
        return view?.entry;
      } on SavedTranslationIndexIssue catch (issue) {
        // Only a host without versioned reads can use the legacy path.
        if (issue != SavedTranslationIndexIssue.upgrade) rethrow;
        if (!mounted || !widget.current()) return null;
      }
    }
    return widget.repository.load(
      widget.bookId,
      widget.chapterIndex,
      matching: true,
    );
  }

  Future<void> _load() async {
    if (_loading || !widget.current()) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    final expected = widget.item;
    SavedTranslation? saved;
    try {
      saved = await _read();
    } catch (error) {
      if (!mounted || !widget.current()) return;
      if (error != SavedTranslationIndexIssue.changed) {
        setState(() {
          _loading = false;
          _failed = true;
        });
        return;
      }
    }
    if (!mounted || !widget.current()) return;
    if (saved == null ||
        saved.bookId != widget.bookId ||
        saved.chapterIndex != widget.chapterIndex ||
        expected != null &&
            (saved.updatedAtMs != expected.updatedAtMs ||
                saved.sourceLang != expected.sourceLang ||
                saved.targetLang != expected.targetLang ||
                saved.title != expected.title ||
                saved.text.length != expected.charCount)) {
      _changed();
      return;
    }
    setState(() {
      _saved = saved;
      _loading = false;
    });
  }

  void _changed() {
    widget.onChanged();
    setState(() {
      _clearFind();
      _loading = false;
      _saved = null;
      _view = null;
    });
  }

  void _clearFind() {
    _find?.dispose();
    _find = null;
    _match = null;
  }

  void _closeFind() {
    if (_find == null) return;
    setState(_clearFind);
    _readerFocus.requestFocus();
  }

  void _jumpToPage() {
    final saved = _saved;
    final pages = _pages.currentState;
    if (saved == null ||
        pages == null ||
        !_foreground ||
        !_visible ||
        _find != null ||
        _findField.hasFocus ||
        !widget.current() ||
        !TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final repository = widget.repository;
    final view = _view;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final incognito = reading?.incognito;
    // The dialog takes focus and covers this route. Keep ownership checks
    // live while the pager handles the route, gestures and layout revision.
    pages.jumpToPage(
      () =>
          mounted &&
          _foreground &&
          _find == null &&
          identical(_saved, saved) &&
          _view == view &&
          saved.bookId == widget.bookId &&
          saved.chapterIndex == widget.chapterIndex &&
          identical(widget.repository, repository) &&
          widget.current() &&
          identical(SecurityScope.maybeOf(context), security) &&
          identical(ReadingScope.maybeOf(context), reading) &&
          reading?.incognito == incognito,
    );
  }

  void _openFind() {
    final view = _view;
    final Object owner = widget.repository;
    if (view == null ||
        owner is! SavedTextSearch ||
        !_foreground ||
        !_visible ||
        !widget.current()) {
      return;
    }
    if (_find != null) {
      _findField.requestFocus();
      return;
    }
    late final ChapterFind search;
    bool current() =>
        mounted &&
        _foreground &&
        _visible &&
        identical(_find, search) &&
        identical(widget.repository, owner) &&
        identical(_saved, view.entry) &&
        widget.current() &&
        ModalRoute.isCurrentOf(context) == true;
    search =
        ChapterFind.saved(
          bookId: view.entry.bookId,
          index: view.entry.chapterIndex,
          original: view.entry.text,
          title: view.entry.title,
          current: current,
          lookup: (query, from, limit) async {
            try {
              return await owner.findSavedText(view, query, from, limit);
            } on SavedTranslationIndexIssue catch (issue) {
              if (current()) {
                if (issue == SavedTranslationIndexIssue.changed) {
                  _changed();
                } else {
                  // Keep the opened copy if the host loses Find support.
                  setState(() {
                    _clearFind();
                    _view = null;
                  });
                }
              }
              rethrow;
            }
          },
        )..addListener(() {
          if (current() && _match != search.match) {
            setState(() => _match = search.match);
          }
        });
    setState(() => _find = search);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (current()) _findField.requestFocus();
    });
  }

  Widget _body(
    BuildContext context,
    SavedTranslation saved, {
    required bool paged,
  }) {
    final s = context.l10n;
    final title = _savedTitle(s, saved.chapterIndex, saved.title);
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        Text(
          _savedSummary(
            s,
            saved.sourceLang,
            saved.targetLang,
            saved.text.length,
          ),
        ),
        if (_savedTime(context, saved.updatedAtMs) case final stamp?)
          Text(stamp, style: Theme.of(context).textTheme.bodySmall),
        const Divider(),
      ],
    );
    final search = _find;
    final content = ChapterBody(
      text: saved.text,
      focus: _match,
      followFocus: _match != null,
      focusStyle: _match == null
          ? null
          : ChapterHighlights.focusStyle(Theme.of(context).colorScheme),
    );
    // Keep the content in the same slot while the toolbar and keyboard
    // change height. Closing Find removes only the highlight and field.
    return Padding(
      padding: Space.gutter,
      child: LayoutBuilder(
        builder: (_, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: box.maxHeight * (search == null ? .3 : .65),
              ),
              child: SingleChildScrollView(
                primary: false,
                child: search != null
                    ? ChapterFindBar(
                        search: search,
                        field: _findField,
                        hint: s.libraryCareFindSavedText,
                        onClose: _closeFind,
                      )
                    : paged
                    ? details
                    : const SizedBox.shrink(),
              ),
            ),
            Expanded(
              child: paged
                  ? _SavedPages(
                      key: _pages,
                      content: content,
                      onJump: search == null ? _jumpToPage : null,
                      // Leave room for the passage above a landscape keyboard.
                      showControls:
                          box.maxHeight >=
                          Space.target * (search == null ? 3 : 6),
                    )
                  : SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          details,
                          if (_view != null)
                            content
                          else
                            SelectableText(
                              saved.text,
                              textDirection: content.directionOf(context),
                              style: Theme.of(context).textTheme.bodyLarge,
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final saved = _saved;
    final canFind = saved != null && _view != null;
    final paged = saved != null && saved.text.length > 24576;
    return PopScope<void>(
      canPop: _find == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _closeFind();
      },
      child: CallbackShortcuts(
        bindings: {
          if (canFind) ...{
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _openFind,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                _openFind,
          },
          if (_find != null)
            const SingleActivator(LogicalKeyboardKey.escape): _closeFind
          else if (paged)
            const SingleActivator(
              LogicalKeyboardKey.keyG,
              includeRepeats: false,
            ): _jumpToPage,
        },
        child: Focus(
          focusNode: _readerFocus,
          autofocus: true,
          child: Scaffold(
            // Only inline Find needs to resize the measured text viewport.
            resizeToAvoidBottomInset: !paged || _find != null,
            appBar: _find != null
                ? null
                : AppBar(
                    title: Text(
                      s.savedTranslationChapter(widget.chapterIndex + 1),
                    ),
                    actions: [
                      if (canFind)
                        IconButton(
                          tooltip: s.libraryCareFindSavedText,
                          onPressed: _openFind,
                          icon: const Icon(Icons.search_rounded),
                        ),
                    ],
                  ),
            body: SafeArea(
              maintainBottomViewPadding: paged && _find == null,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: _loading
                      ? const LinearProgressIndicator()
                      : saved != null
                      ? _body(context, saved, paged: paged)
                      : SingleChildScrollView(
                          child: EmptyPanel(
                            title: s.savedTranslationLoadFailed,
                            message: _failed
                                ? s.savedTranslationStorageHint
                                : s.libraryCareSavedUnavailable,
                            action: _failed
                                ? TextButton(
                                    onPressed: _load,
                                    child: Text(s.retry),
                                  )
                                : TextButton(
                                    onPressed: () =>
                                        Navigator.maybePop(context),
                                    child: Text(s.savedTranslationChapters),
                                  ),
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SavedPages extends StatefulWidget {
  const _SavedPages({
    super.key,
    required this.content,
    required this.showControls,
    required this.onJump,
  });
  final ChapterBody content;
  final bool showControls;
  final VoidCallback? onJump;

  @override
  State<_SavedPages> createState() => _SavedPagesState();
}

class _SavedPagesState extends State<_SavedPages> {
  final _pager = GlobalKey<PagedChapterState>();
  final _progress = ValueNotifier<(PageProgress?, double?)>((null, null));

  void jumpToPage(bool Function() current) {
    if (widget.onJump == null || (_progress.value.$1?.count ?? 0) < 2) return;
    unawaited(_pager.currentState?.jumpToPage(current: current));
  }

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
            content: widget.content,
            initialFraction: 0,
            transitions: false,
            onPartialProgress: (fraction) => _progress.value = (null, fraction),
            onProgress: (progress) => _progress.value = (progress, null),
            // A saved copy has no adjacent chapter to load on overscroll.
            onBoundary: (_) {},
          ),
        ),
        if (widget.showControls)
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
              final jump = progress != null && progress.count > 1
                  ? widget.onJump
                  : null;
              final counter = Center(
                child: Text(
                  position,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              );
              return SizedBox(
                height: Space.target,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: labels.previousPageTooltip,
                      onPressed:
                          (progress == null ? fraction > 0 : progress.page > 0)
                          ? () => _pager.currentState?.step(false)
                          : null,
                      icon: const Icon(Icons.chevron_left_rounded),
                    ),
                    if (progress != null && progress.count > 1)
                      Expanded(
                        child: Slider(
                          value: fraction.clamp(0.0, 1.0).toDouble(),
                          onChanged: (value) =>
                              _pager.currentState?.seek(value),
                          semanticFormatterCallback: (value) =>
                              s.readerProgressPercent((value * 100).round()),
                        ),
                      ),
                    Expanded(
                      child: Semantics(
                        liveRegion: true,
                        button: jump == null ? null : true,
                        child: jump == null
                            ? counter
                            : Tooltip(
                                message: s.imageReaderJump,
                                child: InkWell(
                                  borderRadius: Space.control,
                                  onTap: jump,
                                  child: counter,
                                ),
                              ),
                      ),
                    ),
                    IconButton(
                      tooltip: labels.nextPageTooltip,
                      onPressed:
                          progress == null || progress.page + 1 < progress.count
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
