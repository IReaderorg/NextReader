part of 'source_illustrated_action.dart';

/// Only matching library links participate in illustrated checkpoints.
/// Chapter bodies, grants, layout overrides and plan IDs stay on this route.
class _IllustratedOnlineReader extends StatefulWidget {
  const _IllustratedOnlineReader(this.selection);
  final _IllustratedBook selection;

  @override
  State<_IllustratedOnlineReader> createState() => _IllustratedOnlineReaderState();
}

class _IllustratedOnlineReaderState extends State<_IllustratedOnlineReader>
    with WidgetsBindingObserver {
  final _scaffold = GlobalKey<ScaffoldState>();
  final _viewer = GlobalKey<ImageChapterViewerState>();
  final _display = DisplayRequest();
  late final _volume = ReaderVolumeKeys((up) {
    final action = _options.volume(up: up);
    if (action != null) _move(action);
  });
  late final _requests = ChapterImageRequests(readOnline: _read);
  late final _chapters = <ChapterInfo>[
    for (final chapter in widget.selection.chapters)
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
  bool _lookingUp = true, _dirty = false, _marking = false;
  bool _loadFailed = false, _positionMoved = false;

  IllustratedPosition? _bookmark(int index) =>
      _progress?.bookmark(widget.selection.chapters[index].key);

  ReaderOptions get _options => _settings?.readerOptions ?? const ReaderOptions();
  String get _mode => _override ?? switch (_plan?.chapter.direction) {
    'rtl' => 'rtl',
    'ltr' => 'ltr',
    'vertical' => 'webtoon',
    _ => _settings?.imageReadingMode ?? 'ltr',
  };
  bool get _authorized =>
      mounted &&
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
    WidgetsBinding.instance.addObserver(this);
    _changes = widget.selection.registry.changes.listen((_) => _guard());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    if (!_ready) {
      _ready = true;
      _security = security?..addListener(_guard);
      _settings = settings?..addListener(_guard);
      _private = settings?.incognito;
      _session = security?.coverSession;
      if (_authorized) {
        unawaited(_start());
      } else {
        _expire();
      }
    } else if (security != _security || settings != _settings) {
      _expire();
    }
    _syncDisplay();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) _flush();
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
    widget.selection.close(_plan);
    setState(() {
      _expired = true;
      _revision++;
      _approved = null;
      _plan = null;
      _pictures = null;
      _chrome = true;
    });
  }

  void _syncDisplay() {
    final active = _active;
    final level = active ? _options.windowBrightness : null;
    _display.update(
      active && _settings?.keepScreenOn == true,
      brightness: _chrome && level != null && level < ReaderOptions.minControlsBrightness
          ? null
          : level,
      immersive: active && !_chrome && _options.immersiveMode,
    );
    unawaited(_volume.update(active && _options.volumeKeys));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retire();
    _revision++;
    _approved = null;
    _changes?.cancel();
    _security?.removeListener(_guard);
    _settings?.removeListener(_guard);
    _display.update(false);
    unawaited(_volume.dispose());
    super.dispose();
  }

  Future<void> _start() async {
    final selection = widget.selection;
    final Object store = selection.backend;
    if (_private == false && _security != null && store is IllustratedProgressStore) {
      try {
        final progress = await store.illustratedProgress(
          selection.source,
          selection.book.url,
          bookId: selection.bookId,
        );
        if (!_authorized) return;
        _progress = progress;
        if (progress != null) {
          _marks = [
            for (final chapter in selection.chapters)
              progress.bookmark(chapter.key) != null,
          ];
        }
      } catch (_) {
        _loadFailed = true;
      }
    }
    if (!_authorized) return;
    _lookingUp = false;
    final saved = _progress?.resume;
    final index = saved == null
        ? 0
        : selection.chapters.indexWhere((chapter) => chapter.key == saved.chapterKey);
    await _open(index < 0 ? 0 : index, saved: saved);
  }

  double _restore(IllustratedPlan plan, IllustratedPosition saved) {
    final pages = plan.pages;
    final page = pages.indexWhere((p) => p.key == saved.pageKey);
    if (page < 0 || saved.chapterKey != plan.chapter.key) {
      _positionMoved = true;
      return 0;
    }
    if (_mode != 'webtoon') return pages.length == 1 ? 0 : page / (pages.length - 1);
    // An edition may append pages after a previously completed chapter.
    // Keep an end marker inside its original page instead of skipping ahead.
    final offset = saved.offset == 1000000 && page < pages.length - 1
        ? 999999
        : saved.offset;
    return (page + offset / 1000000) / pages.length;
  }

  IllustratedPosition _location(IllustratedPlan plan) {
    final count = plan.pages.length;
    final strip = _mode == 'webtoon';
    final logical = (_position.clamp(0.0, 1.0) * count * 1000000).round();
    final page = strip
        ? (logical ~/ 1000000).clamp(0, count - 1)
        : (_position * (count - 1)).round().clamp(0, count - 1);
    return (
      chapterKey: plan.chapter.key,
      pageKey: plan.pages[page].key,
      page: page,
      offset: strip ? logical - page * 1000000 : 0,
    );
  }

  void _schedule() {
    if (_progress?.writable != true || _expired) return;
    _dirty = true;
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
    if (!_authorized || progress == null || !progress.writable ||
        plan == null || _pictures == null || settings == null || security == null) {
      return;
    }
    final position = _location(plan);
    final chapter = _chapter;
    final explicit = change != IllustratedChange.resume;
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
          !settings.incognito &&
          !security.sealed &&
          security.coverSession == session &&
          selection.authorized,
    );
    if (!_authorized || _progress != progress) return;
    if (explicit) {
      setState(() {
        _marking = false;
        if (saved) _marks?[chapter] = _bookmark(chapter) != null;
      });
    }
    if (!saved) {
      setState(() => _loadFailed = true);
      notify(context, context.l10n.imageReaderProgressError);
    }
  }

  void _toggleBookmark() {
    if (!_active || _marking) return;
    unawaited(_save(_bookmark(_chapter) == null
        ? IllustratedChange.bookmark
        : IllustratedChange.remove));
  }

  void _retire() {
    final plan = _plan;
    final selection = widget.selection;
    _flush(leaving: true);
    _dirty = false;
    _loaded.clear();
    final pending = _progress?.pending;
    // Let a final checkpoint prove its page against this generation. The
    // incoming chapter can load immediately, without awaiting a database write.
    if (plan != null && pending != null && _authorized) {
      unawaited(pending.then((_) => selection.close(plan)));
    } else {
      selection.close(plan);
    }
  }

  Future<void> _open(
    int index, {
    double position = 0,
    IllustratedPosition? saved,
  }) async {
    if (!_authorized || index < 0 || index >= _chapters.length) return;
    final selection = widget.selection;
    final chapter = selection.chapters[index];
    final revision = ++_revision;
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
      final plan = await selection.backend.illustratedPlan(
        selection.source,
        selection.book.url,
        chapter.key,
      );
      if (revision != _revision || !_authorized) {
        selection.close(plan);
        return;
      }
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
        if (saved != null && _progress != null) _position = _restore(plan, saved);
        _restoring = null;
        if (listEquals(_approved, plan.origins) && !_positionMoved) {
          _activate(plan);
        } else {
          _approved = null;
          _chrome = true;
        }
      });
    } catch (error) {
      if (revision != _revision || !_authorized) return;
      setState(() {
        _issue = SourceFailure.reason(error);
        _approved = null;
        _chrome = true;
      });
    }
    _syncDisplay();
  }

  void _activate(IllustratedPlan plan) {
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

  Future<Uint8List> _read(
    int chapter,
    int page,
    String revision,
    bool Function() visible,
  ) async {
    final plan = _plan;
    final origins = _approved;
    bool current() =>
        visible() &&
        _authorized &&
        _route?.isActive == true &&
        chapter == _chapter &&
        revision == _pictures?.images.revision &&
        identical(_approved, origins);
    const cancelled = SourceFailure(SourceIssue.cancelled);
    if (plan == null ||
        origins == null ||
        page < 0 ||
        page >= plan.pages.length ||
        !current()) {
      throw cancelled;
    }
    // Let quick swipes and long strip flings pass without fetching every
    // transient page. The shared queue still owns both worker slots.
    await Future<void>.delayed(const Duration(milliseconds: 90));
    if (!current()) throw cancelled;
    final selection = widget.selection;
    try {
      final data = await selection.backend.illustratedImage(
        selection.source,
        selection.book.url,
        plan.chapter.key,
        plan.pages[page].id,
        approvedOrigins: origins,
        approved: current,
      );
      if (!current()) throw cancelled;
      if (_progress case final progress?) {
        final first = _loaded.isEmpty;
        _loaded.add(page);
        if (first && mounted) setState(() {});
        if (!_positionMoved &&
            (_dirty || progress.resume?.chapterKey != plan.chapter.key) &&
            _location(plan).page == page) {
          _schedule();
        }
      }
      return data;
    } on SourceFailure catch (failure) {
      if (current() &&
          (failure.issue == SourceIssue.staleModule ||
              failure.issue == SourceIssue.expired ||
              failure.issue == SourceIssue.permissionDenied)) {
        selection.close(plan);
        setState(() {
          _revision++;
          _plan = null;
          _pictures = null;
          _approved = null;
          _issue = failure.issue;
          _chrome = true;
        });
        _syncDisplay();
      }
      rethrow;
    }
  }

  void _move(ReadingAction action) {
    if (!_active) return;
    if (action == ReadingAction.controls) {
      setState(() => _chrome = !_chrome);
      _syncDisplay();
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
      unawaited(_open(_chapter + (forward ? 1 : -1), position: forward ? 0 : 1));
    }
  }

  void _showChapters() {
    if (!_lookingUp) _scaffold.currentState?.openDrawer();
  }

  void _selectChapter(int index) {
    final saved = _bookmark(index);
    final plan = _plan;
    if (index != _chapter) {
      unawaited(_open(index, saved: saved));
    } else if (saved != null && plan != null) {
      final position = _restore(plan, saved);
      if (_positionMoved) notify(context, context.l10n.imageReaderPositionMoved);
      _position = position;
      _viewer.currentState?.restore(position);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final pictures = _pictures;
    final title = _expired ? s.imageReaderOnline : _chapters[_chapter].title;
    return Scaffold(
      key: _scaffold,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLowest,
      extendBodyBehindAppBar: pictures != null,
      appBar: _chrome || pictures == null
          ? AppBar(
              leading: const BackButton(),
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              actions: [
                if (pictures != null && _progress?.writable == true)
                  IconButton(
                    tooltip: _bookmark(_chapter) == null
                        ? s.readerBookmarkChapter
                        : s.readerRemoveBookmark,
                    onPressed: _marking || _loaded.isEmpty ? null : _toggleBookmark,
                    icon: Icon(_bookmark(_chapter) == null
                        ? Icons.bookmark_border_rounded
                        : Icons.bookmark_rounded),
                  ),
                if (!_expired && !_lookingUp && pictures == null && _chapters.length > 1)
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
      drawer: _expired
          ? null
          : ChapterDrawer(
              chapters: _chapters,
              current: _chapter,
              marks: _marks,
              onSelect: _selectChapter,
            ),
      body: pictures == null
          ? SafeArea(child: _review(context))
          : _viewerBody(pictures),
    );
  }

  Widget _review(BuildContext context) {
    final s = context.l10n;
    final issue = _issue;
    if (_expired || issue != null) {
      return EmptyPanel(
        title: s.imageReaderOnline,
        message: _expired ? s.imageReaderAccessExpired : issue!.label(s),
        action: TextButton(
          onPressed: _expired
              ? () => Navigator.pop(context)
              : () => _open(_chapter, position: _position, saved: _restoring),
          child: Text(_expired ? s.close : s.retry),
        ),
      );
    }
    final plan = _plan;
    if (plan == null) return const Center(child: CircularProgressIndicator());
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Space.rail),
        child: ListView(
          padding: const EdgeInsets.all(Space.page),
          children: [
            Text(widget.selection.book.title, style: theme.textTheme.titleLarge),
            Text(widget.selection.source.name, style: theme.textTheme.bodyMedium),
            if (_loadFailed || _positionMoved) ...[
              const SizedBox(height: Space.md),
              Text(
                _loadFailed ? s.imageReaderProgressLoadError : s.imageReaderPositionMoved,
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
            Text(_progress?.writable == true
                ? s.imageReaderOriginsLinkedHint
                : s.imageReaderOriginsHint),
            const SizedBox(height: Space.md),
            for (final origin in plan.origins)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.xs),
                child: Text(
                  origin,
                  textDirection: TextDirection.ltr,
                  style: theme.textTheme.titleSmall,
                ),
              ),
            const SizedBox(height: Space.xl),
            FilledButton(onPressed: () => _approve(plan), child: Text(s.approve)),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
          ],
        ),
      ),
    );
  }

  Widget _viewerBody(ChapterIllustrations pictures) {
    final mode = _mode;
    void forward() => _move(ReadingAction.forward);
    void back() => _move(ReadingAction.backward);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.pageUp): back,
        const SingleActivator(LogicalKeyboardKey.pageDown): forward,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): mode == 'rtl' ? forward : back,
        const SingleActivator(LogicalKeyboardKey.arrowRight): mode == 'rtl' ? back : forward,
        const SingleActivator(LogicalKeyboardKey.home): () => _viewer.currentState?.seek(0),
        const SingleActivator(LogicalKeyboardKey.end): () => _viewer.currentState?.seek(1),
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (_, box) => ImageChapterViewer(
            key: _viewer,
            pictures: pictures,
            size: box.biggest,
            mode: mode,
            options: _options,
            initialFraction: _position,
            chrome: _chrome,
            firstChapter: _chapter == 0,
            lastChapter: _chapter == _chapters.length - 1,
            returnToText: false,
            followSource: _override == null,
            onProgress: (progress) {
              if (pictures != _pictures) return;
              _position = progress;
              _positionMoved = false;
              _schedule();
            },
            onAction: _move,
            onBoundary: _boundary,
            onMode: (value) => setState(() {
              _override = value == 'source' ? null : value;
            }),
            onChapters: _showChapters,
          ),
        ),
      ),
    );
  }
}
