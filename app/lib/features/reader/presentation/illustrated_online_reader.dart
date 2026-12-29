part of 'source_illustrated_action.dart';

/// Only matching library links participate in illustrated checkpoints.
/// Chapter bodies, grants, layout overrides and plan IDs stay on this route.
class _IllustratedOnlineReader extends StatefulWidget {
  const _IllustratedOnlineReader(
    this.selection, {
    super.key,
    this.selected,
    this.controls,
  });

  final _IllustratedBook selection;
  final _SelectedChapter? selected;
  final IllustratedControls? controls;

  @override
  State<_IllustratedOnlineReader> createState() =>
      _IllustratedOnlineReaderState();
}

class _IllustratedOnlineReaderState extends State<_IllustratedOnlineReader>
    with WidgetsBindingObserver {
  final _scaffold = GlobalKey<ScaffoldState>();
  late final _viewer =
      widget.controls?.viewer ?? GlobalKey<ImageChapterViewerState>();
  late final _imageDisplay = widget.controls?.display ?? ImageDisplaySession();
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
    readTrimmedOnline: _owner.backend is SelectedIllustratedSource
        ? (chapter, page, revision, visible, cancel) =>
              _read(chapter, page, revision, visible, cancel, trim: true)
        : null,
    onPageStatus: _pageStatus,
    offlineOnly: () => _cachedOnly,
    loadOnline: () => unawaited(_reloadSelected()),
  );
  late final _IllustratedBook _owner;
  bool _tickerEnabled = false;
  IllustratedIndex? _resolved;
  Future<void> Function()? _cancelLookup;
  String? _reopenChapter;
  bool _reviewChapter = false;
  bool _cachedOnly = false;
  bool _queueing = false;
  bool _renewing = false;
  bool get _needsReview =>
      _reviewChapter ||
      widget.selection.index.token != null && _resolved == null;
  bool get _loading =>
      !_expired &&
      _pictures == null &&
      (_cancelLookup != null ||
          (!_needsReview && _issue == null && _plan == null));
  List<IllustratedChapter> get _catalog {
    if (widget.selected == null) {
      return (_resolved ?? widget.selection.index).chapters;
    }
    final plan = _plan;
    return plan == null ? const [] : [plan.chapter];
  }

  bool get _firstChapter =>
      widget.controls?.first ?? (widget.selected?.index ?? _chapter) == 0;
  bool get _lastChapter =>
      widget.controls?.last ??
      (widget.selected?.index ?? _chapter) ==
          (widget.selected?.chapters?.length ?? _chapters.length) - 1;
  bool get _multiple => !_firstChapter || !_lastChapter;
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

  ReaderOptions get _options {
    final settings = _settings;
    if (settings == null) return const ReaderOptions();
    return _readingStory
        ? settings.readerOptions
        : _imageDisplay.options(settings);
  }

  String get _mode {
    final suggested = switch (_plan?.chapter.direction) {
      'rtl' => 'rtl',
      'ltr' => 'ltr',
      'vertical' => 'webtoon',
      _ => _owner.source.prefersStrip ? 'webtoon' : 'ltr',
    };
    if (_override == 'source') return suggested;
    return _override ??
        widget.controls?.layout?.mode ??
        _settings?.imageModeFor(suggested) ??
        suggested;
  }

  bool get _authorized =>
      mounted &&
      identical(widget.selection, _owner) &&
      !_expired &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      _settings?.incognito == _private &&
      (!widget.selection.source.adult ||
          _security?.session.adultLocked == false) &&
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
      final visit = widget.selected?.visit;
      visit?.bind(_owner.source, _owner.book.url, security, _private);
      _chrome = visit?.chrome ?? true;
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
    if (!mounted) return;
    if (_renewing && _cancelLookup != null) {
      _cancelRequest();
      setState(() => _renewing = false);
      if (_dirty) _schedule();
      return;
    }
    if (!_loading) return;
    _revision++;
    _cancelRequest();
    setState(() {
      _issue = SourceIssue.cancelled;
      _approved = null;
    });
  }

  Future<void> _queueChapter() async {
    final selected = widget.selected;
    final link = selected?.link;
    final revision = _revision;
    bool current() =>
        _active && revision == _revision && !_renewing && _private == false;
    if (_queueing || !current() || selected == null || link == null) return;
    final service = DownloadScope.of(context);
    if (!identical(service.registry, _owner.registry)) return;
    setState(() => _queueing = true);
    try {
      final result = await service.downloadImageChapter(
        source: _owner.source,
        bookUrl: _owner.book.url,
        chapterUrl: selected.chapter.url,
        bookId: link.bookId,
        revision: link.revision,
        ordinal: link.ordinal,
        current: current,
      );
      if (!mounted || !current()) return;
      final s = context.l10n;
      notify(context, switch (result) {
        ReaderDownload.downloaded => s.imageReaderChapterSaved,
        ReaderDownload.pending => s.downloadAlreadyPending,
        ReaderDownload.queued => s.downloadQueuedChapters(1),
      });
    } catch (error) {
      if (!mounted || !current()) return;
      final s = context.l10n;
      notify(
        context,
        error is SourceFailure ? error.issue.label(s) : s.problem(error),
      );
    } finally {
      if (mounted) setState(() => _queueing = false);
    }
  }

  Future<void> _reloadSelected() async {
    final selected = widget.selected;
    if (selected == null || !_active || _renewing || _cancelLookup != null) {
      return;
    }
    final revision = _revision;
    // Keep the cached chapter in place when the reader cancels, goes offline
    // or rejects a new origin. A missing leaf never clears its neighbors.
    if (!listEquals(selected.visit.metadata, _owner.index.origins)) {
      final accepted = await sheet<bool>(
        context,
        Builder(
          builder: (panel) => _IllustratedLookupReview(
            selection: _owner,
            selected: true,
            issue: null,
            approve: () => Navigator.pop(panel, true),
            cancel: () => Navigator.pop(panel, false),
          ),
        ),
      );
      if (accepted != true || !_canLookup(revision)) return;
    }
    if (!mounted || !_canLookup(revision)) return;
    await _openSelected(online: true);
  }

  Future<void> _openSelected({required bool online}) async {
    final selected = widget.selected!;
    final visit = selected.visit;
    final backend = _owner.backend as SelectedIllustratedSource;
    final old = _plan;
    final renewing = old != null;
    if (_cancelLookup != null || !_canLookup(_revision)) return;
    final revision = renewing ? _revision : ++_revision;
    final prior = visit.checkpoint;
    if (prior != null) {
      await prior;
      if (!_canLookup(revision)) return;
      if (identical(visit.checkpoint, prior)) visit.checkpoint = null;
    }
    if (renewing) {
      _flush(leaving: true);
      final pending = _progress?.pending;
      if (pending != null) await pending;
      if (!_canLookup(revision) || old != _plan || _renewing) return;
    }
    final origins = _owner.index.origins;
    final private = _private != false || _security == null;
    bool current() =>
        _canLookup(revision) && (!renewing || _renewing && old == _plan);
    if (!_canLookup(revision)) return;
    if (online) visit.metadata = origins;
    try {
      // A backend may check its guard synchronously, before the first await.
      if (renewing) _renewing = true;
      final request = backend.openIllustratedChapter(
        _owner.source,
        _owner.book.url,
        selected.chapter,
        link: selected.link,
        approvedOrigins: online ? origins : const [],
        adultConsent:
            _owner.source.adult &&
            _owner.registry.allows(true) &&
            _security?.session.adultLocked == false,
        privateReading: private,
        current: current,
      );
      setState(() {
        _issue = null;
        _renewing = renewing;
        _cancelLookup = request.cancel;
      });
      final result = await request.result;
      final plan = result.plan;
      if (!current() || !identical(_cancelLookup, request.cancel)) {
        _owner.close(plan);
        if (mounted && identical(_cancelLookup, request.cancel)) _interrupt();
        return;
      }
      _cancelLookup = null;
      if (plan == null) {
        if (online) throw const SourceFailure(SourceIssue.invalidResponse);
        if (listEquals(visit.metadata, origins)) {
          await _openSelected(online: true);
        } else {
          setState(() => _reviewChapter = true);
        }
        return;
      }
      if (plan.pages.isEmpty || plan.origins.isEmpty) {
        _owner.close(plan);
        throw const SourceFailure(SourceIssue.invalidResponse);
      }
      final approved =
          listEquals(visit.images, plan.origins) &&
          plan.origins.every(_owner.source.effectiveOrigins.contains);
      if (renewing && !approved) {
        if (!mounted) {
          _owner.close(plan);
          return;
        }
        // An online renewal may introduce an independently reviewed CDN.
        // Do not discard available pages just to display the decision.
        final accepted = await confirmReaderAction(
          context,
          context.l10n.imageReaderOrigins,
          plan.origins.join('\n'),
          action: context.l10n.approve,
        );
        if (!mounted || !_canLookup(revision) || old != _plan || !accepted) {
          _owner.close(plan);
          if (mounted) setState(() => _renewing = false);
          return;
        }
        visit.images = plan.origins;
      }
      final progress = result.progress;
      final saved = progress?.resume;
      final resume = old != null
          ? _location(old)
          : saved?.chapterKey == plan.chapter.key
          ? saved
          : progress?.bookmark(plan.chapter.key);
      final movedDuringRefresh = renewing && _dirty;
      if (old != null) {
        _retire();
        _revision++;
      }
      setState(() {
        _cachedOnly = result.cached;
        _renewing = false;
        _reviewChapter = false;
        _lookingUp = false;
        _pictures = null;
        _plan = plan;
        _progress = widget.controls?.readOnlyProgress == true ? null : progress;
        _dirty = movedDuringRefresh && _progress != null;
        _loadFailed = !private && selected.link != null && _progress == null;
        _chapters = _chapterRows();
        _marks = [_bookmark(0) != null];
        _positionMoved = false;
        _position = resume?.chapterKey == plan.chapter.key
            ? _restore(plan, resume!)
            : 0;
        _restoring = null;
        _approved = null;
        if (result.cached || approved || renewing) {
          _approved = List.unmodifiable(plan.origins);
          _activate(plan);
        }
      });
      if (_positionMoved && _pictures != null && mounted) {
        notify(context, context.l10n.imageReaderPositionMoved);
      }
    } catch (error) {
      if (!_authorized || revision != _revision) return;
      final reason = SourceFailure.reason(error);
      setState(() {
        _cancelLookup = null;
        _renewing = false;
        if (!renewing) _issue = reason;
      });
      if (renewing && mounted) {
        notify(context, reason.label(context.l10n));
      } else if (online &&
          reason == SourceIssue.readChapter &&
          selected.onText != null) {
        selected.onText!();
      }
    } finally {
      if (mounted && !_expired) {
        if (_dirty && !_renewing) _schedule();
        _syncDisplay();
      }
    }
  }

  Future<void> _approveLookup() async {
    if (!_needsReview || _cancelLookup != null || !_canLookup(_revision)) {
      return;
    }
    if (widget.selected != null) {
      await _openSelected(online: true);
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
    if (widget.selected != null) {
      await _openSelected(online: false);
      return;
    }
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
    if (!_dirty || !_authorized || (_renewing && !leaving)) return;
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
    if (!_active || _renewing || _marking || !_bookmarkReady.value) return;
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
    // Renewal took a snapshot after the last save. Carry any intervening
    // movement into the new plan instead of invalidating its revision.
    if (!_renewing || leavingReader) _flush(leaving: true);
    _dirty = false;
    _loaded.clear();
    _bookmarkReady.value = false;
    _storyStorage = null;
    final progress = _progress;
    final visit = widget.selected?.visit;
    var pending = progress?.pending;
    if (progress != null && visit != null && _authorized) {
      visit.finish(
        progress,
        confirm: widget.controls != null && _route?.isActive == true,
      );
      pending = visit.checkpoint;
    }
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
      widget.selected?.visit.images = _approved;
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
    void Function(Future<void> Function()) onCancel, {
    bool trim = false,
  }) async {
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
      if (trim && backend is SelectedIllustratedSource) {
        final request = backend.requestIllustratedImage(
          selection.source,
          selection.book.url,
          plan.chapter.key,
          plan.pages[page].id,
          trim: true,
          approvedOrigins: origins,
          approved: current,
        );
        onCancel(request.cancel);
        data = await request.result;
      } else if (backend is IllustratedPageLookup) {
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
      // A failed or restricted page must leave its readable neighbors in
      // place. A revoked source or locked profile is retired by _guard.
      if (current() &&
          widget.selected == null &&
          failure.issue == SourceIssue.staleModule) {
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
      widget.selected?.visit.chrome = _chrome;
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
    if (forward && _lastChapter) {
      Navigator.maybePop(context);
    } else if (!forward && _firstChapter) {
      return;
    } else if (widget.controls case final controls?) {
      controls.turn(forward);
    } else if (widget.selected case final target?) {
      target.onSelected?.call(target.index + (forward ? 1 : -1));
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
    final selected = widget.selected;
    final VoidCallback? download =
        selected?.onDownload ??
        (selected?.link != null &&
                !_owner.source.mayHaveContent &&
                !_owner.source.metadataOnly
            ? _queueChapter
            : null);
    final title = _expired
        ? s.imageReaderOnline
        : widget.selected?.chapter.title ??
              (_lookingUp || _chapter >= _chapters.length
                  ? s.imageReaderOnline
                  : _chapters[_chapter].title);
    final heading = Text(title, maxLines: 1, overflow: TextOverflow.ellipsis);
    return Scaffold(
      key: _scaffold,
      backgroundColor: _readingStory
          ? null
          : Theme.of(context).colorScheme.surfaceContainerLowest,
      extendBodyBehindAppBar: pictures != null && !_readingStory,
      appBar: !loading && _chrome
          ? AppBar(
              leading: const BackButton(),
              title: _cachedOnly && pictures != null
                  ? Tooltip(
                      message: s.imageReaderCachePartial,
                      child: Row(
                        children: [
                          Icon(
                            Icons.offline_bolt_outlined,
                            semanticLabel: s.imageReaderCachedPages,
                          ),
                          const SizedBox(width: Space.sm),
                          Expanded(child: heading),
                        ],
                      ),
                    )
                  : heading,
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
                if (pictures != null && widget.selected != null)
                  if (_renewing)
                    const Padding(
                      padding: EdgeInsets.all(Space.sm),
                      child: LoadingSpinner(),
                    )
                  else
                    IconButton(
                      tooltip: _cachedOnly
                          ? s.imageReaderLoadOnline
                          : s.refresh,
                      icon: Icon(
                        _cachedOnly
                            ? Icons.cloud_download_outlined
                            : Icons.refresh_rounded,
                      ),
                      onPressed: _reloadSelected,
                    ),
                if (pictures != null &&
                    _private == false &&
                    _security != null &&
                    download != null &&
                    copy == null)
                  IconButton(
                    tooltip: s.imageReaderChapterDownload,
                    icon: _queueing
                        ? const LoadingSpinner()
                        : const Icon(Icons.download_for_offline_outlined),
                    onPressed: _renewing || _queueing ? null : download,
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
                      onPressed: _marking || _renewing || !ready
                          ? null
                          : _toggleBookmark,
                      icon: Icon(
                        _bookmark(_chapter) == null
                            ? Icons.bookmark_border_rounded
                            : Icons.bookmark_rounded,
                      ),
                    ),
                  ),
                if (!_expired && !_lookingUp && pictures == null && _multiple)
                  IconButton(
                    tooltip: s.chapters,
                    onPressed: _showChapters,
                    icon: const Icon(Icons.format_list_bulleted_rounded),
                  ),
              ],
            )
          : null,
      drawerEnableOpenDragGesture:
          !_expired && !_lookingUp && _chapters.isNotEmpty,
      drawerEdgeDragWidth: 44,
      onDrawerChanged: (open) {
        _drawer = open;
        widget.controls?.drawerChanged(open);
        _syncDisplay();
      },
      drawer: _expired || _lookingUp || _chapters.isEmpty
          ? null
          : widget.controls?.drawer ?? _onlineDrawer(revision),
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

  Widget _onlineDrawer(int revision) {
    final selected = widget.selected;
    final rows = selected?.chapters;
    if (selected == null || rows == null) {
      return ChapterDrawer(
        chapters: _chapters,
        current: _chapter,
        marks: _marks,
        onSelect: (index) {
          if (revision == _revision) _selectChapter(index);
        },
      );
    }
    return ChapterDrawer(
      chapters: [
        for (final row in rows)
          (
            title: row.title,
            bookmarked: false,
            available: false,
            wasRead: false,
            addedAt: 0.0,
            uploadedAtMs: row.uploadedAtMs,
          ),
      ],
      current: selected.index,
      onSelect: (index) {
        if (_canLookup(revision) && index != selected.index) {
          selected.onSelected?.call(index);
        }
      },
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
        selected: widget.selected != null,
        issue: issue,
        approve: reviewed(_approveLookup),
        cancel: reviewed(() => Navigator.maybePop(context)),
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
                      if (_route?.isCurrent == true) {
                        Navigator.maybePop(context);
                      }
                    }
                  : _lookingUp || widget.selected != null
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
            if (!_chrome && !_expired && !_lookingUp && _multiple)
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
              subtitle: _multiple ? Text(s.imageReaderChoose) : null,
              trailing: _multiple
                  ? const Icon(Icons.format_list_bulleted_rounded)
                  : null,
              onTap: _multiple ? _showChapters : null,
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
            if (widget.selected != null &&
                _private == false &&
                _security != null &&
                !_owner.source.adult) ...[
              const SizedBox(height: Space.md),
              Text(s.imageReaderCacheHint, style: theme.textTheme.bodyMedium),
            ],
            const SizedBox(height: Space.xl),
            FilledButton(
              onPressed: reviewed(() => _approve(plan)),
              child: Text(s.approve),
            ),
            TextButton(
              onPressed: reviewed(() => Navigator.maybePop(context)),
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
        const SingleActivator(
          LogicalKeyboardKey.escape,
          includeRepeats: false,
        ): () =>
            Navigator.maybePop(context),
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
                  firstChapter: _firstChapter,
                  lastChapter: _lastChapter,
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
                  bookLayout: widget.controls?.layout,
                  onLayoutChanged: widget.controls?.choose,
                  hasSavedLayout: widget.controls?.saved ?? false,
                  savingLayout: widget.controls?.saving ?? false,
                  onSaveLayout: widget.controls?.save,
                  options: _options,
                  trimBorders:
                      _owner.backend is SelectedIllustratedSource &&
                      (mode == 'webtoon'
                          ? _options.trimStripBorders
                          : _options.trimPageBorders),
                  onImageDisplay: settings == null
                      ? null
                      : () => unawaited(
                          _imageDisplay.edit(
                            context,
                            settings,
                            canTrim:
                                _owner.backend is SelectedIllustratedSource,
                            current: () =>
                                _authorized &&
                                !_drawer &&
                                !_readingStory &&
                                pictures == _pictures &&
                                _plan == plan &&
                                identical(_settings, settings),
                            refresh: () {
                              setState(() {});
                              _syncDisplay();
                            },
                          ),
                        ),
                  initialFraction: _position,
                  chrome: _chrome,
                  firstChapter: _firstChapter,
                  lastChapter: _lastChapter,
                  returnToText: false,
                  followSource: widget.controls == null
                      ? _override == 'source' ||
                            _override == null &&
                                (_settings?.imageReadingDefault ?? 'source') ==
                                    'source'
                      : null,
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
                    if (widget.controls case final controls?) {
                      final layout = controls.layout;
                      controls.choose((
                        mode: value,
                        fit: layout?.fit ?? _options.imagePageFit,
                        paired: layout?.paired ?? false,
                        cover: layout?.cover ?? true,
                        wide: layout?.wide ?? false,
                      ));
                    } else {
                      setState(() => _override = value);
                    }
                  },
                  onChapters: _showChapters,
                ),
              ),
      ),
    );
  }
}
