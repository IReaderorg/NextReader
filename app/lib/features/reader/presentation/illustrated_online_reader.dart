part of 'source_illustrated_action.dart';

/// Online pages have their own route lifetime. No chapter bodies, grants,
/// layout overrides or positions from this route are written to the library.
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
        unawaited(_open(0));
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
    _revision++;
    widget.selection.close(_plan);
    _approved = null;
    _changes?.cancel();
    _security?.removeListener(_guard);
    _settings?.removeListener(_guard);
    _display.update(false);
    unawaited(_volume.dispose());
    super.dispose();
  }

  Future<void> _open(int index, {double position = 0}) async {
    if (!_authorized || index < 0 || index >= _chapters.length) return;
    final selection = widget.selection;
    final chapter = selection.chapters[index];
    final revision = ++_revision;
    selection.close(_plan);
    setState(() {
      _chapter = index;
      _position = position;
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
        if (listEquals(_approved, plan.origins)) {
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

  void _showChapters() => _scaffold.currentState?.openDrawer();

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
                if (!_expired && pictures == null && _chapters.length > 1)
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
              onSelect: (target) {
                if (target != _chapter) unawaited(_open(target));
              },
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
              : () => _open(_chapter, position: _position),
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
            Text(s.imageReaderOriginsHint),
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
              if (pictures == _pictures) _position = progress;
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
