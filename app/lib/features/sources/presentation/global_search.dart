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
  Source? _selected;
  Timer? _delay;
  List<InstalledSource>? _installations;

  @override
  Object? _review;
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

  @override
  bool _allowed(Source source) =>
      !_expired &&
      !_private &&
      _feeds.containsKey(source) &&
      identical(_installations, _downloads.registry.entries) &&
      (!source.adult || _security?.session.adultLocked != true) &&
      _downloads.registry.allows(source.adult);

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
        owner?.session.adultLocked == true && _feeds.keys.any((s) => s.adult)) {
      _clear();
    }
    _security = owner;
    _session = owner?.coverSession;
    _settings = settings;
    _private = settings?.incognito ?? false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      setState(_clear);
    }
  }

  void _stop() {
    for (final feed in _feeds.values) {
      feed.close();
    }
    _feeds.clear();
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
        // A lifecycle clear can happen while the sheet covers this route.
        ListenableBuilder(
          listenable: _input,
          builder: (_, _) => _SearchConsent(
            query: _query,
            sources: sources,
            selected: _feeds.isEmpty
                ? {
                    for (final source in sources)
                      if (!source.adult) source,
                  }
                : _feeds.keys.toSet(),
            valid: () => current() && identical(entries, registry.entries),
            changes: registry.changes,
          ),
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
        _review = Object();
        _changed = false;
        _online = true;
        _installations = entries;
        final find = FindBooks(_downloads.catalog);
        for (final source in selected) {
          final feed = BrowseFeed(
            [source],
            find,
            authorized: _allowed,
            searchOnly: true,
          );
          _feeds[source] = feed;
          _queued.add(feed);
        }
        _pump();
      });
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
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
      if (mounted) setState(_pump);
    }
  }

  bool _pending(BrowseFeed feed) =>
      _queued.contains(feed) || _running.contains(feed);

  void _next(Source source, BrowseFeed feed) {
    if (!_allowed(source) ||
        !identical(_feeds[source], feed) ||
        ModalRoute.isCurrentOf(context) != true ||
        _pending(feed) ||
        !feed.more) {
      return;
    }
    setState(() {
      _queued.add(feed);
      _pump();
    });
  }

  Widget _footer(Source source, BrowseFeed feed) {
    final s = context.l10n;
    if (_pending(feed)) {
      return LinearProgressIndicator(semanticsLabel: source.name);
    }
    if (feed.errors.isNotEmpty) {
      return SourceRecovery(
        issue: feed.errors.first.issue,
        registry: _downloads.registry,
        source: source,
        name: source.name,
        retry: () => _next(source, feed),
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

  Widget _onlineResults(Widget controls) {
    final sources = _feeds.keys.where(_allowed).toList();
    final selected = _selected ?? sources.singleOrNull;
    if (selected != null && _allowed(selected)) {
      final feed = _feeds[selected]!;
      return BookViewport(
        key: ObjectKey(feed),
        layout: ShelfLayout.list,
        columns: 0,
        header: Column(
          children: [
            controls,
            SectionHeader(selected.name, count: feed.matches.length),
          ],
        ),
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
            SectionHeader(source.name, count: hits.length),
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

  Widget _controls(AppStrings s) {
    final pending = _feeds.values.any(_pending);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Keep duplicate reviews blocked while the sheet is open, but stop
        // showing loading progress once the user is choosing sources.
        if (_reviewing && ModalRoute.isCurrentOf(context) == true)
          const LinearProgressIndicator(),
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
        if (pending) LinearProgressIndicator(semanticsLabel: s.sources),
        if (!_online || _feeds.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: Space.gutter,
            child: Row(
              children: [
                if (_online)
                  for (final source in <Source?>[
                    null,
                    ..._feeds.keys.where(_allowed),
                  ])
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: Space.sm),
                      child: ChoiceChip(
                        label: Text(source?.name ?? s.readerAllSources),
                        selected: _selected == source,
                        onSelected: (_) => setState(() => _selected = source),
                      ),
                    )
                else
                  for (final item in <ShelfRule?, String>{
                    null: s.all,
                    ShelfRule.favorites: s.favorite,
                    ShelfRule.downloaded: s.downloaded,
                    ShelfRule.archived: s.organizeArchived,
                  }.entries)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: Space.sm),
                      child: ChoiceChip(
                        label: Text(item.value),
                        selected: _rule == item.key,
                        onSelected: (_) => setState(() => _rule = item.key),
                      ),
                    ),
              ],
            ),
          ),
      ],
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
    final controls = _controls(s);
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
                  : _online
                  ? _onlineResults(controls)
                  : _GlobalLibraryResults(
                      key: ValueKey((_edit, _rule)),
                      query: _query,
                      rule: _rule,
                      settings: settings,
                      header: controls,
                      onSources: () => unawaited(_choose()),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchConsent extends StatefulWidget {
  const _SearchConsent({
    required this.query,
    required this.sources,
    required this.selected,
    required this.valid,
    required this.changes,
  });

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
    final restricted = sources.any((s) => s.adult);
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
        return ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: Space.md),
          itemCount: sources.length + 2,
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
            if (index > sources.length) {
              return Padding(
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
                        s.readerSourceCount(
                          s.globalSearchOnline,
                          _selected.length,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }
            final source = sources[index - 1];
            return CheckboxListTile.adaptive(
              value: _selected.contains(source),
              title: Text(source.name),
              subtitle: Text(sourceSubtitle(source)),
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
      },
    );
  }
}
