part of 'reader_page.dart';

/// The regular reader surfaces for a chapter without a saved library ordinal.
/// The owner confirms each turn by chapter URL. No notebook, history, preload
/// or position write may be issued for the containing book's ordinal.
class CatalogChapterReader extends StatefulWidget {
  const CatalogChapterReader({
    super.key,
    required this.bookTitle,
    required this.chapters,
    required this.index,
    required this.text,
    required this.settings,
    required this.initialPosition,
    required this.onPosition,
    required this.onSelect,
    required this.onDownload,
    this.siteAction,
  });

  final String bookTitle, text;
  final List<RemoteChapter> chapters;
  final int index;
  final ReadingPreferences settings;
  final double initialPosition;
  final ValueChanged<double> onPosition;
  final ValueChanged<int>? onSelect;
  final VoidCallback? onDownload;
  final Widget? siteAction;

  @override
  State<CatalogChapterReader> createState() => _CatalogChapterReaderState();
}

class _CatalogChapterReaderState extends State<CatalogChapterReader>
    with WidgetsBindingObserver {
  final _scaffold = GlobalKey<ScaffoldState>();
  final _pager = GlobalKey<PagedChapterState>();
  final _pages = ValueNotifier<PageProgress?>(null);
  final _field = FocusNode();
  final _focus = FocusNode();
  late final _position = ValueNotifier<double>(widget.initialPosition);
  late final _scroll = _ReaderScroll(() => _position.value);
  late final _auto = ReaderAutoScroll(
    _scroll,
    widget.settings,
    // A scroll animation is never consent to fetch another remote chapter.
    () => _record(1),
    canRun: () => _active && !_paged && _find == null,
  );
  late final _canFind = ChapterFind.canSearchPrepared(widget.text);
  ChapterFind? _find;
  bool _chrome = true;
  bool _drawer = false;
  int? _afterDrawer;
  bool get _paged => widget.settings.readerOptions.mode == ReadingMode.paged;
  bool get _last => widget.index == widget.chapters.length - 1;

  bool get _active =>
      mounted &&
      !_drawer &&
      readerInForeground &&
      widget.onSelect != null &&
      ModalRoute.of(context)?.isCurrent == true &&
      SecurityScope.maybeOf(context)?.sealed != true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!isReaderForegroundState(state)) _auto.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _find?.dispose();
    _field.dispose();
    _focus.dispose();
    _auto.dispose();
    _scroll.dispose();
    _pages.dispose();
    _position.dispose();
    super.dispose();
  }

  void _record(double fraction) {
    if (!_active || _find != null) return;
    final next = fraction.clamp(0.0, 1.0);
    if (_position.value == next) return;
    _position.value = next;
    widget.onPosition(next);
  }

  void _select(int target) {
    if (!_active ||
        target == widget.index ||
        target < 0 ||
        target >= widget.chapters.length) {
      return;
    }
    _auto.stop();
    widget.onSelect?.call(target);
  }

  void _end() {
    if (!_active) return;
    if (_last) {
      unawaited(Navigator.maybePop(context));
    } else {
      _select(widget.index + 1);
    }
  }

  void _move(ReadingAction action) {
    if (!_active) return;
    if (_find != null) {
      _field.unfocus();
      return;
    }
    _auto.stop();
    if (action == ReadingAction.controls) {
      setState(() => _chrome = !_chrome);
      return;
    }
    final forward = action == ReadingAction.forward;
    if (_paged) {
      unawaited(_pager.currentState?.step(forward));
      return;
    }
    _scroll.movePage(
      context,
      forward: forward,
      animate: widget.settings.readerOptions.animate,
      onBoundary: () => _boundary(action),
    );
  }

  void _boundary(ReadingAction action) {
    if (action == ReadingAction.forward) {
      _end();
    } else if (widget.index > 0) {
      _select(widget.index - 1);
    }
  }

  void _seek(double fraction) {
    if (!_active) return;
    if (_paged) {
      _pager.currentState?.seek(fraction);
    } else if (_scroll.positions.length == 1 &&
        _scroll.position.hasContentDimensions) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent * fraction);
    }
  }

  void _search() {
    if (!_active || _find != null) return;
    _auto.stop();
    final text = widget.text;
    // Prepared search validates offsets in memory. Zero is its local scope;
    // only the displayed text and query go to the Rust text search.
    final search = ChapterFind.prepared(
      bookId: 0,
      index: widget.index,
      original: text,
      title: widget.chapters[widget.index].title,
      current: () => _active && widget.text == text,
      lookup: (query, from, limit) =>
          findSpokenText(text, query, from: from, limit: limit),
    );
    TextRange? match;
    search.addListener(() {
      if (!mounted || _find != search || match == search.match) return;
      setState(() => match = search.match);
    });
    setState(() => _find = search);
    _field.requestFocus();
  }

  void _closeSearch() {
    _find?.dispose();
    setState(() => _find = null);
    _focus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _find == null) _seek(_position.value);
    });
  }

  Future<void> _preferences() async {
    if (!_active) return;
    _auto.stop();
    final fraction = _position.value;
    await sheet<void>(
      context,
      PreferencesSheet(
        settings: widget.settings,
        navigation: ReaderNavigationControls.sections,
      ),
    );
    if (!_active || _paged || _find != null) return;
    // Typography can change the scroll extent while the sheet is open.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_active && _find == null && !_paged && _position.value == fraction) {
        _seek(fraction);
      }
    });
  }

  void _jumpToPage() {
    if (_active && _paged && _find == null) {
      unawaited(_pager.currentState?.jumpToPage(current: () => _active));
    }
  }

  // Materialize only when the drawer is actually opened.
  late final _headings = <ChapterInfo>[
    for (final row in widget.chapters)
      (
        title: row.title,
        bookmarked: false,
        available: false,
        wasRead: false,
        addedAt: 0.0,
        uploadedAtMs: row.uploadedAtMs,
      ),
  ];

  Widget _body(String title) {
    final settings = widget.settings;
    final content = ChapterBody(text: widget.text, focus: _find?.match);
    final chapter = ReaderChapter(
      title: title,
      index: widget.index,
      count: widget.chapters.length,
      active: true,
      settings: settings,
      headerInViewport: !_chrome,
      finding: _find != null,
      pagedBarVisible: _paged && _chrome,
      pages: _paged ? _pages : null,
      onJumpToPage: _paged ? _jumpToPage : null,
      onAction: _move,
      child: !_paged
          ? content
          : PagedChapter(
              key: _pager,
              content: content,
              initialFraction: _position.value,
              transitions: settings.readerOptions.animate,
              canTurn: () => _active && _paged,
              onBoundary: _boundary,
              onPartialProgress: (fraction) {
                if (!mounted || !_paged) return;
                _pages.value = null;
                if (fraction != null) _record(fraction);
              },
              onProgress: (progress) {
                if (!mounted || !_paged) return;
                _pages.value = progress;
                _record(progress.fraction);
              },
            ),
    );
    if (_paged) return chapter;
    return ReaderScrollEvents(
      controller: _auto,
      onFraction: _record,
      child: PullToContinue(
        onNext: _last || _find != null ? null : _end,
        child: SingleChildScrollView(
          key: const Key('reader-scroll'),
          controller: _scroll,
          physics: _last ? null : const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.only(
            left: settings.sideMargin,
            right:
                settings.readerOptions.rightMargin?.toDouble() ??
                settings.sideMargin,
            top: settings.verticalMargin + kToolbarHeight,
            bottom:
                140 +
                (settings.readerOptions.bottomMargin?.toDouble() ??
                    settings.verticalMargin),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              chapter,
              ReaderChapterEnd(
                complete: _last,
                title: title,
                fontFamily: settings.prose.fontFamily,
                fontFamilyFallback: settings.prose.fontFamilyFallback,
                pullHint: true,
                onPressed: _end,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final index = widget.index;
    final title = widget.chapters[index].title;
    final search = _find;
    final controls = _chrome && search == null;
    return PopScope<Object?>(
      canPop: search == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && search != null) _closeSearch();
      },
      child: CallbackShortcuts(
        bindings: _drawer
            ? const {}
            : {
                if (search != null)
                  const SingleActivator(LogicalKeyboardKey.escape): _closeSearch
                else ...{
                  if (_canFind)
                    for (final command in [false, true])
                      SingleActivator(
                        LogicalKeyboardKey.keyF,
                        control: !command,
                        meta: command,
                      ): _search,
                  if (_paged)
                    const SingleActivator(
                      LogicalKeyboardKey.keyG,
                      includeRepeats: false,
                    ): _jumpToPage,
                  for (final key in [
                    LogicalKeyboardKey.pageDown,
                    LogicalKeyboardKey.arrowDown,
                    LogicalKeyboardKey.space,
                  ])
                    SingleActivator(key): () => _move(ReadingAction.forward),
                  for (final key in [
                    LogicalKeyboardKey.pageUp,
                    LogicalKeyboardKey.arrowUp,
                  ])
                    SingleActivator(key): () => _move(ReadingAction.backward),
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      _paged
                      ? _move(ReadingAction.backward)
                      : _select(index - 1),
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      _paged
                      ? _move(ReadingAction.forward)
                      : _select(index + 1),
                  ..._chapterShortcuts(
                    (forward) => _select(index + (forward ? 1 : -1)),
                  ),
                  const SingleActivator(LogicalKeyboardKey.home): () =>
                      _seek(0),
                  const SingleActivator(LogicalKeyboardKey.end): () => _seek(1),
                },
              },
        child: Focus(
          autofocus: true,
          focusNode: _focus,
          child: Scaffold(
            key: _scaffold,
            extendBody: true,
            resizeToAvoidBottomInset: !_paged || search != null || _drawer,
            drawerEnableOpenDragGesture: search == null,
            drawerEdgeDragWidth: 44,
            onDrawerChanged: (open) {
              _auto.stop();
              setState(() => _drawer = open);
              if (_afterDrawer case final target? when !open) {
                _afterDrawer = null;
                _select(target);
              }
            },
            drawer: Builder(
              builder: (_) => ChapterDrawer(
                chapters: _headings,
                current: index,
                onSelect: (target) {
                  if (_drawer) {
                    _afterDrawer = target;
                  } else {
                    _select(target);
                  }
                },
              ),
            ),
            bottomNavigationBar: controls
                ? ReaderNavigationBar(
                    index: index,
                    count: widget.chapters.length,
                    chapterTitle: title,
                    titleAt: (i) => widget.chapters[i].title,
                    jumpToChapter: _select,
                    progress: _position,
                    autoScroll: _paged ? null : _auto,
                    seek: _seek,
                    previous: index == 0 ? null : () => _select(index - 1),
                    next: _last ? null : () => _select(index + 1),
                    chapters: () => _scaffold.currentState?.openDrawer(),
                    onSettings: _preferences,
                  )
                : null,
            body: MediaQuery(
              data: MediaQuery.of(context),
              child: Column(
                children: [
                  if (search != null)
                    _findPanel(
                      context,
                      search: search,
                      field: _field,
                      onClose: _closeSearch,
                    ),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        SafeArea(
                          top: search == null,
                          child: ReaderBackdropSurface(
                            settings: widget.settings,
                            child: Align(
                              alignment: Alignment.topCenter,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 720,
                                ),
                                child: _body(title),
                              ),
                            ),
                          ),
                        ),
                        if (search == null)
                          Align(
                            alignment: Alignment.topCenter,
                            child: controls
                                ? ReaderTopBar(
                                    title: widget.bookTitle,
                                    counter:
                                        _paged && widget.settings.showPageNumber
                                        ? ReaderCounter(
                                            index: index,
                                            count: widget.chapters.length,
                                            pages: _pages,
                                            onJumpToPage: _jumpToPage,
                                          )
                                        : null,
                                    bookmarked: false,
                                    onBookmark: null,
                                    onActions: null,
                                    onFind: _canFind ? _search : null,
                                    siteAction: widget.settings.incognito
                                        ? null
                                        : widget.siteAction,
                                    chapterAction: IconButton(
                                      tooltip: context.l10n.catalogDownload(1),
                                      onPressed: widget.onDownload,
                                      icon: const Icon(Icons.download_outlined),
                                    ),
                                  )
                                : SafeArea(
                                    bottom: false,
                                    child: Semantics(
                                      container: true,
                                      header: true,
                                      button: true,
                                      label: context.l10n.readerShowControls(
                                        title,
                                      ),
                                      onTap: () =>
                                          _move(ReadingAction.controls),
                                      child: const SizedBox(
                                        height: kMinInteractiveDimension,
                                        width: double.infinity,
                                      ),
                                    ),
                                  ),
                          ),
                      ],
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
