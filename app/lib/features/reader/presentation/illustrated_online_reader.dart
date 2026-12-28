part of 'source_illustrated_action.dart';

/// Only matching library links participate in illustrated checkpoints.
/// Chapter bodies, grants, layout overrides and plan IDs stay on this route.
class _IllustratedOnlineReader extends StatefulWidget {
  const _IllustratedOnlineReader(this.selection, {this.requested});
  final _IllustratedBook selection;
  final ({int ordinal, String title})? requested;

  @override
  State<_IllustratedOnlineReader> createState() =>
      _IllustratedOnlineReaderState();
}

class _IllustratedOnlineReaderState extends State<_IllustratedOnlineReader>
    with WidgetsBindingObserver {
  final _scaffold = GlobalKey<ScaffoldState>();
  final _viewer = GlobalKey<ImageChapterViewerState>();
  final _imageDisplay = ImageDisplaySession();
  var _story = GlobalKey<_IllustratedStoryState>();
  PageStorageBucket? _storyStorage;
  bool _withText = true;
  bool get _readingStory =>
      _withText && _storyStorage != null && _pictures != null;
  final _display = DisplayRequest();
  late final _volume = ReaderVolumeKeys((up) {
    final action = _options.volume(up: up);
    if (action != null) _move(action);
  });
  late final _requests = ChapterImageRequests(
    readOnline: _read,
    onPageStatus: _pageStatus,
  );
  late final _IllustratedBook _owner;
  bool _tickerEnabled = false;
  IllustratedIndex? _resolved;
  Future<void> Function()? _cancelLookup;
  String? _reopenChapter;
  bool _requestedHandled = false;
  bool _chooseChapter = false;
  bool get _needsReview =>
      widget.selection.index.token != null && _resolved == null;
  bool get _loading =>
      !_expired &&
      _pictures == null &&
      (_cancelLookup != null ||
          (!_needsReview && _issue == null && _plan == null));
  List<IllustratedChapter> get _catalog =>
      (_resolved ?? widget.selection.index).chapters;
  late List<ChapterInfo> _chapters = _chapterRows();

  List<ChapterInfo> _chapterRows() => [
    for (final chapter in _catalog)
      (
        title: chapter.title,
        bookmarked: false,
        available: false,
        wasRead: false,
        addedAt: 0.0,
        uploadedAtMs: null,
      ),
  ];

  StreamSubscription<void>? _changes;
  ModalRoute<dynamic>? _route;
  SecurityController? _security;
  ReadingPreferences? _settings;
  int? _session;
  bool? _private;
  bool _ready = false, _expired = false;
  bool _drawer = false, _chrome = true;
  int _revision = 0, _chapter = 0;
  double _position = 0;
  String? _override;
  List<String>? _approved;
  IllustratedPlan? _plan;
  ChapterIllustrations? _pictures;
  SourceIssue? _issue;
  IllustratedProgress? _progress;
  IllustratedPosition? _restoring;
  List<bool>? _marks;
  Timer? _checkpoint;
  final _loaded = <int>{};
  final _bookmarkReady = ValueNotifier<bool>(false);
  bool _lookingUp = true, _dirty = false, _marking = false;
  bool _loadFailed = false, _positionMoved = false;

  IllustratedPosition? _bookmark(int index) =>
      _progress?.bookmark(_catalog[index].key);

  ReaderOptions get _options =>
      _settings?.readerOptions ?? const ReaderOptions();
  String get _mode =>
      _override ??
      switch (_plan?.chapter.direction) {
        'rtl' => 'rtl',
        'ltr' => 'ltr',
        'vertical' => 'webtoon',
        _ => _settings?.imageReadingMode ?? 'ltr',
      };
  bool get _authorized =>
      mounted &&
      identical(widget.selection, _owner) &&
      !_expired &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      _settings?.incognito == _private &&
      widget.selection.authorized;
  bool get _active =>
      _authorized &&
      _pictures != null &&
      !_drawer &&
      _route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _owner = widget.selection;
    WidgetsBinding.instance.addObserver(this);
    _changes = widget.selection.registry.changes.listen((_) => _guard());
  }

  @override
  void didUpdateWidget(_IllustratedOnlineReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.selection, _owner)) {
      _expire();
      _syncDisplay();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final registry = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads
        .registry;
    if (registry != null && !identical(registry, _owner.registry)) {
      _expire();
      _syncDisplay();
      return;
    }
    if (!_ready) {
      _ready = true;
      _security = security?..addListener(_guard);
      _settings = settings?..addListener(_guard);
      _private = settings?.incognito;
      _session = security?.coverSession;
      if (!_authorized) {
        _expire();
      } else if (!_needsReview) {
        unawaited(_start());
      }
    } else if (security != _security || settings != _settings) {
      _expire();
    }
    if (_route?.isCurrent == false) _interrupt();
    _syncDisplay();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      _flush();
      _interrupt();
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _expire();
    }
    _syncDisplay();
  }

  void _guard() {
    if (!mounted) return;
    if (!_authorized) _expire();
    _syncDisplay();
  }

  void _expire() {
    if (!mounted || _expired) return;
    _checkpoint?.cancel();
    _progress = null;
    _marks = null;
    _restoring = null;
    _loaded.clear();
    _cancelRequest();
    _owner.close(_plan);
    _owner.closeIndex(_resolved);
    setState(() {
      _expired = true;
      _revision++;
      _resolved = null;
      _chapters = const [];
      _approved = null;
      _plan = null;
      _pictures = null;
      _storyStorage = null;
      _chrome = true;
    });
  }

  void _syncDisplay() {
    final active = _active;
    final level = active ? _options.windowBrightness : null;
    _display.update(
      active && _settings?.keepScreenOn == true,
      brightness:
          _chrome &&
              level != null &&
              level < ReaderOptions.minControlsBrightness
          ? null
          : level,
      immersive: active && !_chrome && _options.immersiveMode,
    );
    unawaited(_volume.update(active && _options.volumeKeys));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelRequest();
    _retire(leavingReader: true);
    _bookmarkReady.dispose();
    _revision++;
    _approved = null;
    _changes?.cancel();
    _security?.removeListener(_guard);
    _settings?.removeListener(_guard);
    _display.update(false);
    unawaited(_volume.dispose());
    super.dispose();
  }

  bool _canLookup(int revision) =>
      revision == _revision &&
      _authorized &&
      _route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _cancelRequest() {
    final cancel = _cancelLookup;
    _cancelLookup = null;
    if (cancel != null) {
      unawaited(Future<void>.sync(cancel).catchError((Object _) {}));
    }
  }

  void _interrupt() {
    // Progress and pre-indexed chapter plans have no native cancel handle.
    // Invalidate their delivery too, without retiring an approved viewer.
    if (!mounted || !_loading) return;
    _revision++;
    _cancelRequest();
    setState(() {
      _issue = SourceIssue.cancelled;
      _approved = null;
    });
  }

  Future<void> _approveLookup() async {
    if (!_needsReview || _cancelLookup != null || !_canLookup(_revision)) {
      return;
    }
    final selection = widget.selection;
    final lookup = selection.lookup;
    if (lookup == null) return;
    final review = selection.index;
    final revision = ++_revision;
    try {
      final request = lookup.resolveIllustratedIndex(
        selection.source,
        selection.book.url,
        review,
        approved: () => _canLookup(revision),
      );
      setState(() {
        _issue = null;
        _cancelLookup = request.cancel;
      });
      final result = await request.result;
      if (!_canLookup(revision)) {
        selection.closeIndex(result);
        if (revision == _revision) _interrupt();
        return;
      }
      if (result.token == null ||
          result.token!.isEmpty ||
          result.token == review.token ||
          !listEquals(result.origins, review.origins) ||
          result.chapters.isEmpty) {
        selection.closeIndex(result);
        throw SourceFailure(
          result.chapters.isEmpty
              ? SourceIssue.chapterMissing
              : SourceIssue.invalidResponse,
        );
      }
      setState(() {
        _cancelLookup = null;
        _resolved = _snapshotIndex(result);
        _chapters = _chapterRows();
      });
    } catch (error) {
      if (revision != _revision || !_authorized) return;
      setState(() {
        _cancelLookup = null;
        _issue = SourceFailure.reason(error);
      });
      return;
    }
    await _start();
  }

  Future<void> _start() async {
    final revision = ++_revision;
    if (_issue != null) setState(() => _issue = null);
    if (!_canLookup(revision)) {
      _interrupt();
      return;
    }
    final selection = widget.selection;
    final Object store = selection.backend;
    if (_progress == null &&
        _private == false &&
        _security != null &&
        store is IllustratedProgressStore) {
      IllustratedProgress? progress;
      var failed = false;
      try {
        progress = await store.illustratedProgress(
          selection.source,
          selection.book.url,
          bookId: selection.bookId,
        );
      } catch (_) {
        failed = true;
      }
      if (!_canLookup(revision)) {
        if (revision == _revision) _interrupt();
        return;
      }
      _progress = progress;
      _loadFailed = failed;
    }
    if (_progress case final progress?) {
      _marks = [
        for (final chapter in _catalog) progress.bookmark(chapter.key) != null,
      ];
    }
    _lookingUp = false;
    final requested = widget.requested;
    if (!_requestedHandled && requested != null) {
      _requestedHandled = true;
      // The illustrated index has opaque chapter keys. Its order can differ
      // from the saved catalog. Never default to the first or last read page.
      final title = requested.title.trim();
      final matches = [
        for (var i = 0; i < _catalog.length; i++)
          if (title.isNotEmpty && _catalog[i].title.trim() == title) i,
      ];
      if (matches.length != 1) {
        setState(() {
          _chooseChapter = true;
          _chapter = requested.ordinal.clamp(0, _catalog.length - 1).toInt();
          _issue = SourceIssue.chapterMissing;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _chooseChapter) _showChapters();
        });
        return;
      }
      final target = matches.single;
      final resume = _progress?.resume;
      await _open(
        target,
        saved: resume?.chapterKey == _catalog[target].key ? resume : null,
      );
      return;
    }
    final reopen = _reopenChapter;
    _reopenChapter = null;
    final saved = reopen == null ? _progress?.resume : _restoring;
    final key = reopen ?? saved?.chapterKey;
    final index = key == null
        ? 0
        : _catalog.indexWhere((chapter) => chapter.key == key);
    await _open(
      index < 0 ? 0 : index,
      position: reopen == null || index < 0 ? 0 : _position,
      saved: saved,
    );
  }

  double _restore(IllustratedPlan plan, IllustratedPosition saved) {
    final pages = plan.pages;
    final page = saved.pageKey.isEmpty
        ? -1
        : pages.indexWhere((p) => p.key == saved.pageKey);
    if (page < 0 || saved.chapterKey != plan.chapter.key) {
      _positionMoved = true;
      return 0;
    }
    if (_mode != 'webtoon') {
      return pages.length == 1 ? 0 : page / (pages.length - 1);
    }
    // An edition may append pages after a previously completed chapter.
    // Keep an end marker inside its original page instead of skipping ahead.
    final offset = saved.offset == 1000000 && page < pages.length - 1
        ? 999999
        : saved.offset;
    return (page + offset / 1000000) / pages.length;
  }

  IllustratedPosition _location(IllustratedPlan plan, {int? exposed}) {
    final count = plan.pages.length;
    final strip = _mode == 'webtoon';
    final logical = _position.clamp(0.0, 1.0) * count;
    final anchor = strip
        ? (logical + 1e-9).floor().clamp(0, count - 1)
        : (_position * (count - 1)).round().clamp(0, count - 1);
    // A transformed spread or strip can hide its scroll anchor. An offset
    // belongs only to the original page, never to a different exposed leaf.
    final page = exposed != null && exposed >= 0 && exposed < count
        ? exposed
        : anchor;
    return (
      chapterKey: plan.chapter.key,
      pageKey: plan.pages[page].key,
      page: page,
      offset: strip && page == anchor
          ? ((logical - page) * 1000000).round().clamp(
              0,
              _position >= 1 ? 1000000 : 999999,
            )
          : 0,
    );
  }

  void _updateBookmark(IllustratedPlan plan) {
    if (_progress?.writable == true && plan == _plan) {
      _bookmarkReady.value = _loaded.contains(_location(plan).page);
    }
  }

  void _schedule() {
    if (_progress?.writable != true || _expired) return;
    _dirty = true;
    // Retain the intent while waiting for the visible page's first frame.
    // Neighboring pages can finish in any order.
    final plan = _plan;
    if (plan == null || !_loaded.contains(_location(plan).page)) return;
    _checkpoint ??= Timer(const Duration(milliseconds: 1200), _flush);
  }

  void _flush({bool leaving = false}) {
    _checkpoint?.cancel();
    _checkpoint = null;
    if (!_dirty || !_authorized) return;
    if (!leaving && _progress?.pending != null) {
      _schedule();
      return;
    }
    unawaited(_save(IllustratedChange.resume));
  }

  Future<void> _save(IllustratedChange change) async {
    final progress = _progress;
    final plan = _plan;
    final settings = _settings;
    final security = _security;
    if (!_authorized ||
        progress == null ||
        !progress.writable ||
        plan == null ||
        _pictures == null ||
        settings == null ||
        security == null) {
      return;
    }
    final explicit = change != IllustratedChange.resume;
    final position = _location(
      plan,
      exposed: explicit && !_readingStory
          ? _viewer.currentState?.visiblePage()
          : null,
    );
    if (!_loaded.contains(position.page)) {
      if (explicit) notify(context, context.l10n.readerBookmarkFailed);
      return;
    }
    final selection = widget.selection;
    final session = _session;
    _dirty = false;
    if (explicit) setState(() => _marking = true);
    final saved = await progress.write(
      position,
      plan.pages[position.page].id,
      change,
      allowed: () =>
          !_expired &&
          !settings.incognito &&
          !security.sealed &&
          security.coverSession == session &&
          selection.authorized,
    );
    if (!mounted || !_authorized || _progress != progress) return;
    if (explicit) {
      // A catalog can expire or reorder while the checkpoint is pending.
      final chapter = _catalog.indexWhere(
        (row) => row.key == position.chapterKey,
      );
      setState(() {
        _marking = false;
        if (saved && chapter >= 0) {
          _marks?[chapter] = _bookmark(chapter) != null;
        }
      });
    }
    if (!saved) {
      setState(() => _loadFailed = true);
      notify(context, context.l10n.imageReaderProgressError);
    }
  }

  void _toggleBookmark() {
    if (!_active || _marking || !_bookmarkReady.value) return;
    unawaited(
      _save(
        _bookmark(_chapter) == null
            ? IllustratedChange.bookmark
            : IllustratedChange.remove,
      ),
    );
  }

  void _retire({bool leavingReader = false}) {
    final plan = _plan;
    final selection = _owner;
    final index = leavingReader ? _resolved : null;
    _flush(leaving: true);
    _dirty = false;
    _loaded.clear();
    _bookmarkReady.value = false;
    _storyStorage = null;
    final pending = _progress?.pending;
    void release() {
      selection.close(plan);
      selection.closeIndex(index);
    }

    // Let a final checkpoint prove its page against this generation. The
    // incoming chapter can load immediately, without awaiting a database write.
    if ((plan != null || index != null) && pending != null && _authorized) {
      unawaited(pending.then((_) => release()));
    } else {
      release();
    }
  }

  Future<void> _open(
    int index, {
    double position = 0,
    IllustratedPosition? saved,
  }) async {
    if (!_authorized ||
        _needsReview ||
        index < 0 ||
        index >= _chapters.length) {
      return;
    }
    final selection = widget.selection;
    final chapter = _catalog[index];
    final catalog = _resolved;
    final revision = ++_revision;
    _cancelRequest();
    _retire();
    setState(() {
      _chooseChapter = false;
      _chapter = index;
      _position = position;
      _restoring = saved;
      _positionMoved = false;
      _issue = null;
      _plan = null;
      _pictures = null;
    });
    _syncDisplay();
    try {
      final IllustratedPlan plan;
      if (catalog == null) {
        plan = await selection.backend.illustratedPlan(
          selection.source,
          selection.book.url,
          chapter.key,
        );
      } else {
        if (!_canLookup(revision)) {
          throw const SourceFailure(SourceIssue.cancelled);
        }
        final request = selection.lookup!.resolveIllustratedPlan(
          selection.source,
          selection.book.url,
          catalog,
          chapter.key,
          approved: () =>
              _canLookup(revision) && _resolved?.token == catalog.token,
        );
        _cancelLookup = request.cancel;
        plan = await request.result;
      }
      if (!_canLookup(revision)) {
        selection.close(plan);
        if (revision == _revision) _interrupt();
        return;
      }
      _cancelLookup = null;
      if (plan.chapter.key != chapter.key ||
          plan.origins.isEmpty ||
          plan.pages.isEmpty) {
        selection.close(plan);
        throw const SourceFailure(SourceIssue.invalidResponse);
      }
      setState(() {
        _plan = plan;
        if (_progress != null && plan.pages.any((page) => page.key.isEmpty)) {
          _progress = null;
          _marks = null;
          _loadFailed = true;
        }
        if (saved != null) _position = _restore(plan, saved);
        _restoring = null;
        // A chapter-only host can recur in a later plan. Only reuse an
        // explicit session approval for the source's installed origins.
        if (!_positionMoved &&
            listEquals(_approved, plan.origins) &&
            plan.origins.every(selection.source.effectiveOrigins.contains)) {
          _activate(plan);
        } else {
          _approved = null;
        }
      });
    } catch (error) {
      if (revision != _revision || !_authorized) return;
      final issue = SourceFailure.reason(error);
      final renew =
          catalog != null &&
          (issue == SourceIssue.staleModule || issue == SourceIssue.expired);
      if (renew) selection.closeIndex(catalog);
      setState(() {
        _cancelLookup = null;
        if (renew) {
          _resolved = null;
          _reopenChapter = chapter.key;
          _chapters = const [];
          _marks = null;
          _lookingUp = true;
        }
        _issue = issue;
        _approved = null;
      });
    }
    _syncDisplay();
  }

  void _activate(IllustratedPlan plan) {
    if (plan.pages.any(
      (page) => page.beforeText.isNotEmpty || page.afterText.isNotEmpty,
    )) {
      // Only scroll offsets survive a gallery visit. The bucket belongs to
      // this approved chapter and is discarded with the plan.
      _storyStorage = PageStorageBucket();
      _story = GlobalKey<_IllustratedStoryState>();
    }
    if (plan.textOmitted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active && _plan == plan) {
          notify(context, context.l10n.imageReaderTextOmitted);
        }
      });
    }
    _pictures = (
      bookId: 0,
      index: _chapter,
      reader: null,
      prepared: false,
      requests: _requests,
      images: (
        revision: _revision.toString(),
        items: [
          for (final (index, item) in plan.pages.indexed)
            (
              sequence: index,
              offset: 0,
              preparedOffset: null,
              width: item.width,
              height: item.height,
              alt: item.alt,
              bytes: 0,
            ),
        ],
      ),
    );
  }

  void _approve(IllustratedPlan plan) {
    if (!_authorized ||
        _drawer ||
        _route?.isCurrent != true ||
        _plan != plan ||
        _pictures != null) {
      return;
    }
    setState(() {
      _approved = List<String>.unmodifiable(plan.origins);
      _activate(plan);
    });
    _syncDisplay();
  }

  // Opening the chapter drawer pauses controls, not image requests.
  bool _currentPage(int chapter, int page, String revision) =>
      _tickerEnabled &&
      _canLookup(_revision) &&
      _approved != null &&
      chapter == _chapter &&
      revision == _pictures?.images.revision &&
      revision == _revision.toString() &&
      page >= 0 &&
      page < (_plan?.pages.length ?? 0);

  void _pageStatus(int chapter, int page, String revision, bool ready) {
    final plan = _plan;
    final progress = _progress;
    if (plan == null ||
        progress == null ||
        !_currentPage(chapter, page, revision)) {
      return;
    }
    final changed = ready ? _loaded.add(page) : _loaded.remove(page);
    if (!changed || _location(plan).page != page) return;
    _updateBookmark(plan);
    if (!ready) {
      _checkpoint?.cancel();
      _checkpoint = null;
    } else if (!_positionMoved &&
        (_dirty || progress.resume?.chapterKey != plan.chapter.key)) {
      _schedule();
    }
  }

  Future<Uint8List> _read(
    int chapter,
    int page,
    String revision,
    bool Function() visible,
    void Function(Future<void> Function()) onCancel,
  ) async {
    final plan = _plan;
    final origins = _approved;
    final story = _readingStory;
    bool current() =>
        visible() &&
        _currentPage(chapter, page, revision) &&
        plan == _plan &&
        story == _readingStory &&
        identical(_approved, origins);
    const cancelled = SourceFailure(SourceIssue.cancelled);
    if (plan == null ||
        origins == null ||
        page < 0 ||
        page >= plan.pages.length ||
        !current()) {
      throw cancelled;
    }
    final selection = widget.selection;
    try {
      final backend = selection.backend;
      final Uint8List data;
      if (backend is IllustratedPageLookup) {
        final request = (backend as IllustratedPageLookup)
            .requestIllustratedImage(
              selection.source,
              selection.book.url,
              plan.chapter.key,
              plan.pages[page].id,
              approvedOrigins: origins,
              approved: current,
            );
        onCancel(request.cancel);
        data = await request.result;
      } else {
        data = await backend.illustratedImage(
          selection.source,
          selection.book.url,
          plan.chapter.key,
          plan.pages[page].id,
          approvedOrigins: origins,
          approved: current,
        );
      }
      if (!current()) throw cancelled;
      return data;
    } on SourceFailure catch (failure) {
      if (current() &&
          (failure.issue == SourceIssue.staleModule ||
              failure.issue == SourceIssue.expired ||
              failure.issue == SourceIssue.permissionDenied)) {
        _checkpoint?.cancel();
        _checkpoint = null;
        _dirty = false;
        _loaded.clear();
        _bookmarkReady.value = false;
        // A replacement plan may reorder pages or change direction. Keep
        // only the logical location for Retry, including in private sessions.
        _restoring = _location(plan);
        selection.close(plan);
        setState(() {
          _revision++;
          _plan = null;
          _pictures = null;
          _storyStorage = null;
          _approved = null;
          _issue = failure.issue;
        });
        _syncDisplay();
      }
      rethrow;
    }
  }

  void _toggleStory() {
    final plan = _plan;
    if (!_active || _storyStorage == null || plan == null) return;
    // Panning a zoomed spread or strip can hide the saved page without
    // moving its scroll controller. Capture the exposed leaf before disposal.
    final page = _readingStory ? null : _viewer.currentState?.visiblePage();
    setState(() {
      _withText = !_withText;
      _chrome = true;
    });
    if (page != null) _storyPage(plan, page);
    _syncDisplay();
  }

  void _storyPage(IllustratedPlan plan, int page) {
    if (!_canLookup(_revision) ||
        !_readingStory ||
        plan != _plan ||
        _location(plan).page == page) {
      return;
    }
    // Keep the gallery's coordinate system, including an offset in a long
    // strip when the reader simply switches views without changing pages.
    final count = plan.pages.length;
    // The story owns its page controls and active list. Keep the scaffold,
    // chapter drawer and shortcuts mounted without rebuilding on each turn.
    _position = _mode == 'webtoon'
        ? page / count
        : count == 1
        ? 0
        : page / (count - 1);
    _positionMoved = false;
    _updateBookmark(plan);
    _schedule();
  }

  void _move(ReadingAction action) {
    if (!_active) return;
    if (action == ReadingAction.controls) {
      setState(() => _chrome = !_chrome);
      _syncDisplay();
    } else if (_readingStory) {
      _story.currentState?.step(action == ReadingAction.forward, scroll: true);
    } else {
      _viewer.currentState?.step(action == ReadingAction.forward);
    }
  }

  void _boundary(ReadingAction action) {
    if (!_active) return;
    final forward = action == ReadingAction.forward;
    if (forward && _chapter == _chapters.length - 1) {
      Navigator.pop(context);
    } else {
      unawaited(
        _open(_chapter + (forward ? 1 : -1), position: forward ? 0 : 1),
      );
    }
  }

  void _showChapters() {
    if (_canLookup(_revision) && !_lookingUp && _chapters.isNotEmpty) {
      _scaffold.currentState?.openDrawer();
    }
  }

  void _selectChapter(int index) {
    if (!_canLookup(_revision) ||
        _lookingUp ||
        index < 0 ||
        index >= _chapters.length) {
      return;
    }
    final saved = _bookmark(index);
    final plan = _plan;
    if (index != _chapter || plan == null && !_loading) {
      unawaited(_open(index, saved: saved));
    } else if (saved != null && plan != null) {
      final previous = _position;
      _positionMoved = false;
      final position = _restore(plan, saved);
      if (_positionMoved) {
        notify(context, context.l10n.imageReaderPositionMoved);
      }
      _position = position;
      _updateBookmark(plan);
      if (_readingStory) {
        _story.currentState?.seek(_location(plan).page);
        // The page callback sees the restored position and is a no-op.
        // Keep the checkpoint pending until the target image is ready.
        if (!_positionMoved && position != previous) _schedule();
        setState(() {});
      } else {
        _viewer.currentState?.restore(position);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pictures = _pictures;
    final plan = _plan;
    final loading = _loading;
    final revision = _revision;
    final copy = plan?.download;
    final title = _expired || _lookingUp || _chapter >= _chapters.length
        ? s.imageReaderOnline
        : _chapters[_chapter].title;
    return Scaffold(
      key: _scaffold,
      backgroundColor: _readingStory
          ? null
          : Theme.of(context).colorScheme.surfaceContainerLowest,
      extendBodyBehindAppBar: pictures != null && !_readingStory,
      appBar: !loading && _chrome
          ? AppBar(
              leading: const BackButton(),
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              actions: [
                if (pictures != null && _storyStorage != null)
                  IconButton.filledTonal(
                    tooltip: _readingStory
                        ? s.imageReaderImagesOnly
                        : s.imageReaderWithText,
                    icon: Icon(
                      _readingStory
                          ? Icons.photo_library_outlined
                          : Icons.chrome_reader_mode_outlined,
                    ),
                    onPressed: _toggleStory,
                  ),
                if (pictures != null && copy != null && _private == false)
                  IconButton(
                    tooltip: s.attachmentSaveToLibrary,
                    icon: const Icon(Icons.download_for_offline_outlined),
                    onPressed: () => saveIllustratedChapter(
                      context,
                      source: widget.selection.source,
                      book: widget.selection.book.url,
                      bookId: widget.selection.bookId,
                      item: copy,
                      current: () => _active && plan == _plan,
                    ),
                  ),
                if (pictures != null && _progress?.writable == true)
                  ValueListenableBuilder<bool>(
                    valueListenable: _bookmarkReady,
                    builder: (context, ready, _) => IconButton(
                      tooltip: _bookmark(_chapter) == null
                          ? s.readerBookmarkChapter
                          : s.readerRemoveBookmark,
                      onPressed: _marking || !ready ? null : _toggleBookmark,
                      icon: Icon(
                        _bookmark(_chapter) == null
                            ? Icons.bookmark_border_rounded
                            : Icons.bookmark_rounded,
                      ),
                    ),
                  ),
                if (!_expired &&
                    !_lookingUp &&
                    pictures == null &&
                    _chapters.length > 1)
                  IconButton(
                    tooltip: s.chapters,
                    onPressed: _showChapters,
                    icon: const Icon(Icons.format_list_bulleted_rounded),
                  ),
              ],
            )
          : null,
      drawerEnableOpenDragGesture: false,
      onDrawerChanged: (open) {
        _drawer = open;
        _syncDisplay();
      },
      drawer: _expired || _lookingUp || _chapters.isEmpty
          ? null
          : ChapterDrawer(
              chapters: _chapters,
              current: _chapter,
              marks: _marks,
              onSelect: (index) {
                if (revision == _revision) _selectChapter(index);
              },
            ),
      body: pictures != null
          ? _viewerBody(pictures)
          : !loading && _chrome
          ? SafeArea(child: _review(context))
          : CallbackShortcuts(
              bindings: {
                const SingleActivator(
                  LogicalKeyboardKey.escape,
                  includeRepeats: false,
                ): () =>
                    Navigator.maybePop(context),
              },
              child: Focus(
                autofocus: true,
                skipTraversal: true,
                child: ReaderLoadView(
                  child: !loading
                      ? _review(context)
                      : _cancelLookup == null
                      ? null
                      : _IllustratedLookupProgress(
                          label: _needsReview
                              ? s.imageReaderLoadingChapters
                              : s.imageReaderLoadingPages,
                          onCancel: () {
                            if (revision == _revision) _interrupt();
                          },
                        ),
                ),
              ),
            ),
    );
  }

  Widget _review(BuildContext context) {
    final s = context.l10n;
    final issue = _issue;
    final revision = _revision;
    VoidCallback reviewed(VoidCallback action) => () {
      if (_tickerEnabled && !_drawer && _canLookup(revision)) action();
    };

    if (!_expired && _needsReview) {
      return _IllustratedLookupReview(
        selection: widget.selection,
        issue: issue,
        approve: reviewed(_approveLookup),
        cancel: reviewed(() => Navigator.pop(context)),
      );
    }
    if (!_expired && _chooseChapter) {
      return EmptyPanel(
        title: widget.requested!.title,
        message: SourceIssue.chapterMissing.label(s),
        action: FilledButton(
          onPressed: _showChapters,
          child: Text(s.chapters),
        ),
      );
    }
    if (_expired || issue != null) {
      return EmptyPanel(
        title: s.imageReaderOnline,
        message: _expired ? s.imageReaderAccessExpired : issue!.label(s),
        action: Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton(
              onPressed: _expired
                  ? () {
                      if (_route?.isCurrent == true) Navigator.pop(context);
                    }
                  : _lookingUp
                  ? reviewed(_start)
                  : reviewed(
                      () => _open(
                        _chapter,
                        position: _position,
                        saved: _restoring,
                      ),
                    ),
              child: Text(_expired ? s.close : s.retry),
            ),
            if (!_chrome && !_expired && !_lookingUp && _chapters.length > 1)
              TextButton(onPressed: _showChapters, child: Text(s.chapters)),
          ],
        ),
      );
    }
    final plan = _plan!;
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Space.rail),
        child: ListView(
          padding: const EdgeInsets.all(Space.page),
          children: [
            Text(
              widget.selection.book.title,
              style: theme.textTheme.titleLarge,
            ),
            Text(
              widget.selection.source.name,
              style: theme.textTheme.bodyMedium,
            ),
            if (_loadFailed || _positionMoved) ...[
              const SizedBox(height: Space.md),
              Text(
                _loadFailed
                    ? s.imageReaderProgressLoadError
                    : s.imageReaderPositionMoved,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: Space.lg),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(plan.chapter.title),
              subtitle: _chapters.length > 1 ? Text(s.imageReaderChoose) : null,
              trailing: _chapters.length > 1
                  ? const Icon(Icons.format_list_bulleted_rounded)
                  : null,
              onTap: _chapters.length > 1 ? _showChapters : null,
            ),
            const Divider(),
            const SizedBox(height: Space.md),
            Text(s.imageReaderOrigins, style: theme.textTheme.titleMedium),
            const SizedBox(height: Space.sm),
            Text(
              _progress?.writable == true
                  ? s.imageReaderOriginsLinkedHint
                  : s.imageReaderOriginsHint,
            ),
            const SizedBox(height: Space.md),
            ..._illustratedOrigins(theme, plan.origins),
            const SizedBox(height: Space.xl),
            FilledButton(
              onPressed: reviewed(() => _approve(plan)),
              child: Text(s.approve),
            ),
            TextButton(
              onPressed: reviewed(() => Navigator.pop(context)),
              child: Text(s.cancel),
            ),
          ],
        ),
      ),
    );
  }

  Widget _viewerBody(ChapterIllustrations pictures) {
    final mode = _mode;
    final plan = _plan!;
    final settings = _settings;
    final story = _readingStory;
    bool current() =>
        _active &&
        pictures == _pictures &&
        story == _readingStory &&
        mode == _mode;
    void move(ReadingAction action) {
      if (current()) _move(action);
    }

    void boundary(ReadingAction action) {
      if (current()) _boundary(action);
    }

    void forward() => move(ReadingAction.forward);
    void back() => move(ReadingAction.backward);
    void turn(bool next) {
      if (!current()) return;
      if (story) {
        _story.currentState?.step(next);
      } else {
        _viewer.currentState?.step(next);
      }
    }

    void end(bool last) {
      if (!current()) return;
      if (story) {
        _story.currentState?.seek(last ? plan.pages.length - 1 : 0);
      } else {
        _viewer.currentState?.seek(last ? 1 : 0);
      }
    }

    return CallbackShortcuts(
      bindings: {
        if (story && plan.pages.length > 1)
          const SingleActivator(
            LogicalKeyboardKey.keyG,
            includeRepeats: false,
          ): () {
            if (current()) _story.currentState?.jumpToPage();
          },
        const SingleActivator(LogicalKeyboardKey.pageUp): back,
        const SingleActivator(LogicalKeyboardKey.pageDown): forward,
        if (story || mode == 'webtoon')
          const SingleActivator(LogicalKeyboardKey.arrowUp): back,
        if (story || mode == 'webtoon')
          const SingleActivator(LogicalKeyboardKey.arrowDown): forward,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            turn(mode == 'rtl'),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            turn(mode != 'rtl'),
        const SingleActivator(LogicalKeyboardKey.home): () => end(false),
        const SingleActivator(LogicalKeyboardKey.end): () => end(true),
      },
      child: Focus(
        autofocus: true,
        child: story
            ? PageStorage(
                bucket: _storyStorage!,
                child: _IllustratedStory(
                  key: _story,
                  plan: plan,
                  pictures: pictures,
                  initialPage: _location(plan).page,
                  rtl: mode == 'rtl',
                  chrome: _chrome,
                  options: _options,
                  firstChapter: _chapter == 0,
                  lastChapter: _chapter == _chapters.length - 1,
                  onPage: (page) => _storyPage(plan, page),
                  onGallery: _toggleStory,
                  onAction: move,
                  onBoundary: boundary,
                  onChapters: _showChapters,
                  isActive: current,
                ),
              )
            : LayoutBuilder(
                builder: (_, box) => ImageChapterViewer(
                  key: _viewer,
                  pictures: pictures,
                  size: box.biggest,
                  mode: mode,
                  options: settings == null
                      ? _options
                      : _imageDisplay.options(settings),
                  onImageDisplay: settings == null
                      ? null
                      : () => unawaited(
                          _imageDisplay.edit(
                            context,
                            settings,
                            current: () =>
                                _authorized &&
                                !_drawer &&
                                !_readingStory &&
                                pictures == _pictures &&
                                _plan == plan &&
                                identical(_settings, settings),
                            refresh: () => setState(() {}),
                          ),
                        ),
                  initialFraction: _position,
                  chrome: _chrome,
                  firstChapter: _chapter == 0,
                  lastChapter: _chapter == _chapters.length - 1,
                  returnToText: false,
                  followSource: _override == null,
                  onProgress: (progress) {
                    if (_route?.isActive != true ||
                        _readingStory ||
                        pictures != _pictures ||
                        mode != _mode) {
                      return;
                    }
                    _position = progress;
                    _positionMoved = false;
                    _updateBookmark(plan);
                    _schedule();
                  },
                  onAction: move,
                  onBoundary: boundary,
                  onMode: (value) {
                    if (!current()) return;
                    setState(
                      () => _override = value == 'source' ? null : value,
                    );
                  },
                  onChapters: _showChapters,
                ),
              ),
      ),
    );
  }
}
