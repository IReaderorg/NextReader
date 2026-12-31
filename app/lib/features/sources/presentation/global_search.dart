part of 'browse_page.dart';

class _GlobalSearch extends _CatalogPage {
  const _GlobalSearch({required super.onSave});

  @override
  State<_GlobalSearch> createState() => _GlobalSearchState();
}

/// Editing and keyboard submission are always local. A source search belongs
/// to one reviewed submission and the exact visible installation snapshot.
class _GlobalSearchState extends _CatalogState<_GlobalSearch>
    with WidgetsBindingObserver {
  final _input = TextEditingController();
  final _queued = <BrowseFeed>{};
  final _running = <BrowseFeed>{};
  final _feeds = <Source, BrowseFeed>{};
  // Sibling feeds can finish while a source's recovery window is open.
  // Keep its callback bound to the same submitted feed across those builds.
  final _retryFeed = <Source, VoidCallback>{};
  late final StreamSubscription<void> _changes;
  SecurityController? _security;
  ReadingPreferences? _settings;
  int? _session;
  int _edit = 0;
  bool _private = false;
  bool _online = false;
  bool _reviewing = false;
  bool _changed = false;
  String _query = '';
  ShelfRule? _rule;
  LibraryMode? _media;
  Source? _selected;
  Timer? _delay;
  List<InstalledSource>? _installations;

  @override
  _SearchReview? _review;
  @override
  bool get _globalSearch => true;
  @override
  bool get _fromSearch => true;
  @override
  bool get _expired =>
      !mounted ||
      _security?.sealed == true ||
      _security?.coverSession != _session ||
      _settings?.incognito != _private ||
      !identical(DownloadScope.of(context), _downloads);

  bool get _reviewActive =>
      !_expired &&
      !_private &&
      identical(_installations, _downloads.registry.entries);

  bool _allowsRating(bool adult) =>
      (!adult || _security?.session.adultLocked != true) &&
      _downloads.registry.allows(adult);

  @override
  bool _allowed(Source source) =>
      _reviewActive &&
      _feeds.containsKey(source) &&
      _allowsRating(source.adult);

  List<Source> get _visibleSources {
    final review = _review;
    if (review == null || !_reviewActive) return const [];
    return _allowsRating(true) ? review.all : review.general;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _changes = _downloads.registry.changes.listen((_) {
      if (!mounted) return;
      setState(() {
        if (_review != null &&
            !identical(_installations, _downloads.registry.entries)) {
          _stop();
          _changed = true;
        }
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final downloads = context
        .dependOnInheritedWidgetOfExactType<DownloadScope>();
    if (!identical(_downloads, downloads?.downloads) ||
        !identical(_security, owner) ||
        !identical(_settings, settings) ||
        _session != owner?.coverSession ||
        _private != settings?.incognito ||
        owner?.sealed == true ||
        owner?.session.adultLocked == true && _review?.hasAdult == true) {
      _clear();
    }
    _security = owner;
    _session = owner?.coverSession;
    _settings = settings;
    _private = settings?.incognito ?? false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        _security?.sealed == true) {
      setState(_clear);
    }
  }

  void _stop() {
    for (final feed in _feeds.values) {
      feed.close();
    }
    _feeds.clear();
    _retryFeed.clear();
    _queued.clear();
    _selected = null;
    _review = null;
    _installations = null;
    _online = false;
    _saved.clear();
  }

  void _clear() {
    _edit++;
    _delay?.cancel();
    _input.clear();
    _query = '';
    _rule = null;
    _media = null;
    _changed = false;
    _stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _changes.cancel();
    _delay?.cancel();
    _stop();
    _input.dispose();
    super.dispose();
  }

  void _local(String text, {bool submit = false}) {
    if (_expired) return;
    final request = ++_edit;
    _delay?.cancel();
    final query = text.trim();
    if (submit) FocusScope.of(context).unfocus();
    setState(() {
      _stop();
      _changed = false;
      _query = submit ? query : '';
    });
    if (submit || query.isEmpty) return;
    _delay = Timer(const Duration(milliseconds: 200), () {
      if (!_expired && request == _edit) setState(() => _query = query);
    });
  }

  Future<void> _choose() async {
    if (_reviewing || _private || _expired || _query.isEmpty) return;
    final route = ModalRoute.of(context);
    final request = _edit;
    bool current() =>
        !_expired &&
        !_private &&
        _edit == request &&
        _query == _input.text.trim() &&
        _input.value.composing.isCollapsed;
    if (!current() || route?.isCurrent != true) return;
    final registry = _downloads.registry;
    FocusScope.of(context).unfocus();
    setState(() => _reviewing = true);
    try {
      try {
        await registry.load();
      } catch (_) {
        if (mounted && current() && route?.isCurrent == true) {
          notify(context, context.l10n.sourceHubLoadFailed);
        }
        return;
      }
      if (!mounted || !current() || route?.isCurrent != true) return;
      final entries = registry.entries;
      final sources = searchableSources(registry)
          .where((s) => !s.adult || _security?.session.adultLocked != true)
          .toList();
      if (sources.isEmpty) {
        notify(context, context.l10n.sourceHubNoSearch);
        return;
      }
      final selected = await sheet<List<Source>>(
        context,
        _SearchConsent(
          query: _query,
          sources: sources,
          selected: {
            for (final source in sources)
              if (_feeds.isEmpty ? !source.adult : _feeds.containsKey(source))
                source,
          },
          valid: () =>
              current() &&
              route?.isActive == true &&
              identical(entries, registry.entries),
          changes: registry.changes,
        ),
      );
      if (!mounted ||
          selected == null ||
          selected.isEmpty ||
          !current() ||
          route?.isCurrent != true) {
        return;
      }
      if (!identical(entries, registry.entries) ||
          selected.any(
            (s) => s.adult && _security?.session.adultLocked == true,
          )) {
        notify(context, context.l10n.globalSearchChanged);
        return;
      }
      setState(() {
        _stop();
        _changed = false;
        _online = true;
        _installations = entries;
        for (final source in selected) {
          _queueFirstPage(source);
        }
        _review = _SearchReview(_feeds.keys);
        _pump();
      });
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  void _queueFirstPage(Source source) {
    _feeds[source]?.close();
    final feed = BrowseFeed(
      [source],
      FindBooks(_downloads.catalog),
      authorized: _allowed,
      searchOnly: true,
    );
    _feeds[source] = feed;
    _retryFeed[source] = () => _next(source, feed);
    _queued.add(feed);
  }

  // Each feed retains its own cursor, so a retry never replays a successful
  // sibling. Cancelled requests occupy a slot until their adapter returns.
  void _pump() {
    while (_running.length < 3 && _queued.isNotEmpty) {
      final feed = _queued.first;
      _queued.remove(feed);
      if (!_allowed(feed.sources.single)) continue;
      _running.add(feed);
      unawaited(_load(feed));
    }
  }

  Future<void> _load(BrowseFeed feed) async {
    try {
      if (feed.query.isEmpty) {
        await feed.restart(query: _query);
      } else {
        await feed.load();
      }
    } finally {
      _running.remove(feed);
      // A retired feed can free a slot for a newly approved search, but its
      // reply has no effect on a replacement local query.
      if (mounted && (_queued.isNotEmpty || _currentFeed(feed))) {
        setState(_pump);
      }
    }
  }

  bool _currentFeed(BrowseFeed feed) =>
      identical(_feeds[feed.sources.single], feed);

  bool _pending(BrowseFeed feed) =>
      _queued.contains(feed) || _running.contains(feed);

  void _next(Source source, BrowseFeed feed, {bool refresh = false}) {
    if (!_allowed(source) ||
        !identical(_feeds[source], feed) ||
        !_online ||
        _reviewing ||
        _query.isEmpty ||
        _input.text.trim() != _query ||
        !_input.value.composing.isCollapsed ||
        ModalRoute.isCurrentOf(context) != true ||
        _pending(feed) ||
        (!refresh && !feed.more)) {
      return;
    }
    setState(() {
      if (refresh) {
        _queueFirstPage(source);
      } else {
        _queued.add(feed);
      }
      _pump();
    });
  }

  Widget _sourceHeader(Source source, BrowseFeed feed) => Row(
    children: [
      Expanded(child: SectionHeader(source.name, count: feed.matches.length)),
      SourceRefreshButton(
        onPressed: _pending(feed) || _reviewing
            ? null
            : () => _next(source, feed, refresh: true),
      ),
    ],
  );

  Widget _footer(Source source, BrowseFeed feed) {
    final s = context.l10n;
    if (_pending(feed)) {
      return Semantics(label: source.name, child: const LoadingBar());
    }
    if (feed.errors.isNotEmpty) {
      return SourceRecovery(
        key: ObjectKey(feed.errors),
        issue: feed.errors.first.issue,
        registry: _downloads.registry,
        source: source,
        name: source.name,
        retry: _retryFeed[source],
      );
    }
    if (feed.matches.isEmpty) {
      return Padding(padding: Space.gutter, child: Text(s.noResultsFound));
    }
    if (!feed.more) return const SizedBox.shrink();
    return TextButton(
      onPressed: () => _next(source, feed),
      child: Text(s.nextPage),
    );
  }

  Widget _onlineResults(AppStrings s) {
    final sources = _visibleSources;
    final controls = _controls(s, const [], null, sources: sources);
    final selected = _selected ?? sources.singleOrNull;
    if (selected != null && _allowed(selected)) {
      final feed = _feeds[selected]!;
      return BookViewport(
        key: ObjectKey(feed),
        layout: ShelfLayout.list,
        columns: 0,
        header: Column(children: [controls, _sourceHeader(selected, feed)]),
        itemCount: feed.matches.length,
        itemBuilder: (_, i, layout) => _tile(feed.matches[i], layout),
        footer: _footer(selected, feed),
      );
    }
    return ListView.builder(
      itemCount: sources.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return controls;
        final source = sources[index - 1];
        final feed = _feeds[source]!;
        final hits = feed.matches;
        return Column(
          key: ObjectKey(feed),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sourceHeader(source, feed),
            for (final hit in hits.take(3)) _tile(hit, ShelfLayout.list),
            if (hits.length > 3)
              TextButton(
                onPressed: () => setState(() => _selected = source),
                child: Text(
                  context.l10n.readerSourceCount(context.l10n.all, hits.length),
                ),
              ),
            if (hits.length <= 3 || feed.errors.isNotEmpty || _pending(feed))
              _footer(source, feed),
          ],
        );
      },
    );
  }

  Widget _controls(
    AppStrings s,
    List<LibraryMode> modes,
    LibraryMode? active, {
    List<Source> sources = const [],
  }) {
    final pending = _queued.isNotEmpty || _running.any(_currentFeed);
    Widget choice(
      String label, {
      required bool selected,
      required VoidCallback choose,
      IconData? icon,
    }) => Padding(
      padding: const EdgeInsetsDirectional.only(end: Space.sm),
      child: ChoiceChip(
        avatar: icon == null ? null : Icon(icon, size: 18),
        label: Text(label),
        selected: selected,
        onSelected: (_) {
          if (!selected) setState(choose);
        },
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Keep duplicate reviews blocked while the sheet is open, but stop
        // showing loading progress once the user is choosing sources.
        if (_reviewing && ModalRoute.isCurrentOf(context) == true)
          const LoadingBar(),
        if (_changed)
          Padding(padding: Space.gutter, child: Text(s.globalSearchChanged)),
        if (!_private)
          Padding(
            padding: Space.gutter,
            child: Wrap(
              spacing: Space.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_review != null) ...[
                  ChoiceChip(
                    label: Text(s.library),
                    selected: !_online,
                    onSelected: (_) => setState(() => _online = false),
                  ),
                  ChoiceChip(
                    label: Text(s.readerSourceCount(s.sources, _feeds.length)),
                    selected: _online,
                    onSelected: (_) => setState(() => _online = true),
                  ),
                  IconButton(
                    tooltip: s.filter,
                    onPressed: _reviewing ? null : _choose,
                    icon: const Icon(Icons.tune_rounded),
                  ),
                  if (pending)
                    IconButton(
                      tooltip: s.globalSearchStop,
                      onPressed: () => setState(_stop),
                      icon: const Icon(Icons.stop_circle_outlined),
                    ),
                ] else
                  FilledButton.tonalIcon(
                    onPressed: _reviewing ? null : _choose,
                    icon: const Icon(Icons.travel_explore_rounded),
                    label: Text(s.globalSearchOnline),
                  ),
              ],
            ),
          ),
        if (pending) Semantics(label: s.sources, child: const LoadingBar()),
        if (_online && sources.length > 1)
          SizedBox(
            height: 32 + MediaQuery.textScalerOf(context).scale(20),
            child: ListView.builder(
              key: const PageStorageKey(('global-filters', true)),
              scrollDirection: Axis.horizontal,
              padding: Space.gutter,
              itemCount: sources.length + 1,
              itemBuilder: (context, index) {
                final source = index == 0 ? null : sources[index - 1];
                return Center(
                  child: choice(
                    source?.name ?? s.readerAllSources,
                    selected: _selected == source,
                    choose: () {
                      if (source == null || _allowed(source)) {
                        _selected = source;
                      }
                    },
                  ),
                );
              },
            ),
          )
        else if (!_online)
          SingleChildScrollView(
            key: const PageStorageKey(('global-filters', false)),
            scrollDirection: Axis.horizontal,
            padding: Space.gutter,
            child: Row(
              children: [
                choice(
                  s.all,
                  selected: active == null && _rule == null,
                  choose: () {
                    _rule = null;
                    _media = null;
                  },
                ),
                for (final mode in modes)
                  choice(
                    mode.title(s),
                    icon: mode.icon,
                    selected: active == mode,
                    choose: () {
                      _rule = null;
                      _media = mode;
                    },
                  ),
                for (final item in <ShelfRule, String>{
                  ShelfRule.favorites: s.favorite,
                  ShelfRule.downloaded: s.downloaded,
                  ShelfRule.archived: s.organizeArchived,
                }.entries)
                  choice(
                    item.value,
                    selected: _rule == item.key,
                    choose: () {
                      _media = null;
                      _rule = item.key;
                    },
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _results(AppStrings s, ReadingPreferences settings) {
    if (_online) return _onlineResults(s);
    final Object library = _downloads.library;
    final views = settings.libraryModes;
    final queries =
        views.enabled &&
            library is LibraryMediaQueries &&
            SavedMediaShelf.available(context)
        ? library
        : null;
    final modes = [
      if (queries != null)
        for (final mode in LibraryMode.values)
          if (mode.mediaOnly && views.visible.contains(mode)) mode,
    ];
    final active = modes.contains(_media) ? _media : null;
    final controls = _controls(s, modes, active);
    final mode = active ?? LibraryMode.universal;
    final media = queries == null || _rule != null
        ? null
        : LibraryMediaView(
            queries: queries,
            registry: _downloads.registry,
            settings: settings,
            mode: mode,
            style: views.style(mode),
            search: _query,
            showResume: false,
            onSources: () => unawaited(_choose()),
            openItem: SavedMediaShelf.openItem,
          );
    // A dedicated mode owns its vertical viewport and cursor. Only All
    // embeds a horizontal rail in the paged book results.
    if (active != null && media != null) {
      return LayoutBuilder(
        builder: (context, box) => Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight / 2),
              child: SingleChildScrollView(primary: false, child: controls),
            ),
            Expanded(child: media),
          ],
        ),
      );
    }
    return _GlobalLibraryResults(
      key: ValueKey((_edit, _rule)),
      query: _query,
      rule: _rule,
      settings: settings,
      header: controls,
      media: media,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final settings = _settings;
    if (_expired || settings == null) {
      return Scaffold(
        appBar: AppBar(title: Text(s.globalSearch)),
        body: Center(child: SourceMessage(s.shelfUnavailable)),
      );
    }
    return Scaffold(
      body: SourceBody(
        child: Column(
          children: [
            HomeToolbar(
              s.globalSearch,
              controller: _input,
              hint: s.shelfSearch,
              onSearch: _local,
              onSubmit: (text) => _local(text, submit: true),
              onClear: _input.text.isEmpty ? null : () => setState(_clear),
              onClose: () => Navigator.maybePop(context),
            ),
            Expanded(
              child: _query.isEmpty
                  ? SingleChildScrollView(
                      child: SourceMessage(
                        _private ? s.globalSearchPrivate : s.globalSearchHint,
                        icon: Icons.search_rounded,
                      ),
                    )
                  : _results(s, settings),
            ),
          ],
        ),
      ),
    );
  }
}

// One identity per approved submission. Paging and retries replace feeds,
// never the selected providers. Permissions are evaluated on every use.
class _SearchReview {
  _SearchReview(Iterable<Source> sources) : all = List.unmodifiable(sources);

  final List<Source> all;
  late final general = all.where((s) => !s.adult).toList(growable: false);
  bool get hasAdult => general.length != all.length;
}

class _SearchConsent extends StatefulWidget {
  _SearchConsent({
    required this.query,
    required this.sources,
    required this.selected,
    required this.valid,
    required this.changes,
  }) : restricted = sources.any((s) => s.adult);

  final bool restricted;
  final String query;
  final List<Source> sources;
  final Set<Source> selected;
  final bool Function() valid;
  final Stream<void> changes;

  @override
  State<_SearchConsent> createState() => _SearchConsentState();
}

class _SearchConsentState extends State<_SearchConsent> {
  late final _selected = {...widget.selected};

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final sources = widget.sources;
    final restricted = widget.restricted;
    bool current() =>
        security?.sealed != true &&
        (!restricted || security?.session.adultLocked != true) &&
        reading?.incognito == false &&
        widget.valid();
    return StreamBuilder<void>(
      stream: widget.changes,
      builder: (context, _) {
        if (!current()) {
          return SingleChildScrollView(
            child: SourceMessage(
              s.globalSearchChanged,
              action: TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(s.close),
              ),
            ),
          );
        }
        final actions = Padding(
          padding: Space.gutter,
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(s.cancel),
              ),
              FilledButton(
                onPressed: _selected.isEmpty
                    ? null
                    : () {
                        if (current() &&
                            ModalRoute.isCurrentOf(context) == true) {
                          Navigator.pop(
                            context,
                            sources.where(_selected.contains).toList(),
                          );
                        }
                      },
                child: Text(
                  s.readerSourceCount(s.globalSearchOnline, _selected.length),
                ),
              ),
            ],
          ),
        );
        final choices = ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: Space.md),
          itemCount: sources.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: Space.gutter,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.globalSearchConsent,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: Space.sm),
                    Text(
                      widget.query,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    if (sources.length > 1 && !restricted)
                      TextButton(
                        onPressed: () => setState(() {
                          if (_selected.isEmpty) {
                            _selected.addAll(sources);
                          } else {
                            _selected.clear();
                          }
                        }),
                        child: Text(
                          _selected.isEmpty ? s.selectAll : s.deselectAll,
                        ),
                      ),
                  ],
                ),
              );
            }
            final source = sources[index - 1];
            final types = sourceTypesLabel(s, source.supportedTypes);
            return CheckboxListTile.adaptive(
              value: _selected.contains(source),
              title: Text(source.name),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(sourceSubtitle(source)),
                  if (types != null) Text(types),
                ],
              ),
              onChanged: (checked) => setState(() {
                if (checked == true) {
                  _selected.add(source);
                } else {
                  _selected.remove(source);
                }
              }),
            );
          },
        );
        // Keep consent reachable without scrolling through every provider.
        // Allow the buttons themselves to scroll on short or zoomed screens.
        return LayoutBuilder(
          builder: (context, box) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: choices),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .45),
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(vertical: Space.sm),
                  child: actions,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
