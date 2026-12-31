part of 'similar_titles.dart';

class _SimilarSourceSearch extends StatefulWidget {
  const _SimilarSourceSearch({
    required this.page,
    required this.suggestion,
    required this.catalog,
    required this.options,
  });
  final SimilarTitles page;
  final Book? suggestion;
  final SimilarCatalog catalog;
  final SimilarOptions options;

  @override
  State<_SimilarSourceSearch> createState() => _SimilarSourceSearchState();
}

class _SimilarSourceSearchState extends State<_SimilarSourceSearch>
    with WidgetsBindingObserver {
  SecurityController? _owner;
  int? _session;
  StreamSubscription<void>? _changes;
  bool _started = false, _expired = false, _loading = true, _failed = false;
  bool _searching = false;
  ModalRoute<dynamic>? _route;
  int _revision = 0;
  List<InstalledSource> _targets = const [];
  List<String> _terms = const [];
  String? _term;
  List<BookMatch>? _results;
  int _failures = 0;

  SimilarTitles get page => widget.page;
  String get _title => widget.suggestion?.title ?? page.title;
  String? get _sourceId =>
      widget.suggestion == null ? page.sourceId : widget.suggestion!.sourceId;
  SourceRegistry get registry => page.service.registry;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final owner = SecurityScope.maybeOf(context);
    if (_started) {
      if (!identical(owner, _owner) || !_allowed) _expire();
      return;
    }
    _started = true;
    _owner = owner;
    _session = owner?.coverSession;
    WidgetsBinding.instance.addObserver(this);
    page.settings.addListener(_policyChanged);
    owner?.addListener(_policyChanged);
    unawaited(_prepare());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    page.settings.removeListener(_policyChanged);
    _owner?.removeListener(_policyChanged);
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) _expire();
  }

  bool get _allowed =>
      mounted &&
      !_expired &&
      !page.settings.incognito &&
      identical(widget.options, page.settings.similarTitles) &&
      _owner?.sealed != true &&
      _owner?.coverSession == _session &&
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.detached;

  bool _eligible(InstalledSource entry) =>
      entry.enabled &&
      entry.source.canSearch &&
      (!entry.source.adult || _owner?.session.adultLocked != true) &&
      identical(registry.find(entry.source.id), entry);

  bool get _current =>
      _allowed && _targets.every(_eligible) && _route?.isCurrent == true;

  void _policyChanged() {
    if (!_allowed || !_targets.every(_eligible)) _expire();
  }

  void _expire() {
    if (!mounted || _expired) return;
    setState(() {
      _expired = true;
      _revision++;
      _terms = const [];
      _targets = const [];
      _term = null;
      _results = null;
    });
  }

  Future<void> _prepare() async {
    try {
      await registry.load();
      if (!_allowed) return;
      _changes = registry.changes.listen((_) => _expire());
      final sourceId = _sourceId;
      final original = sourceId == null ? null : registry.find(sourceId);
      if (sourceId != null &&
          (original == null ||
              !original.enabled ||
              original.source.adult && _owner?.session.adultLocked == true)) {
        _expire();
        return;
      }
      final entries = {
        for (final entry in registry.entries)
          if (_eligible(entry)) entry.source.id: entry,
      };
      final plan = await widget.catalog.planSimilar(
        title: _title,
        sourceId: sourceId,
        visibleSources: entries.keys.toList(growable: false),
        options: widget.options,
      );
      if (!_allowed) return;
      final ids = plan.sourceIds.toSet();
      if (ids.length > 8 ||
          ids.any(
            (id) => !entries.containsKey(id) || !_eligible(entries[id]!),
          )) {
        _expire();
        return;
      }
      _targets = [for (final id in ids) entries[id]!];
      _terms = plan.terms
          .where((term) => term.trim().isNotEmpty)
          .toSet()
          .toList();
      _term = _terms.firstOrNull;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _search() async {
    final term = _term;
    if (_searching || term == null || !_current || _targets.isEmpty) return;
    final request = ++_revision;
    bool active() => request == _revision && _current;
    final approved = {
      for (final entry in _targets) entry.source.id: entry.source,
    };
    bool authorized(Source source) =>
        active() && identical(approved[source.id], source);
    setState(() {
      _searching = true;
      _failures = 0;
      _failed = false;
      _results = null;
    });
    try {
      final response = await FindBooks(page.service.catalog)(
        approved.values.toList(growable: false),
        term,
        1,
        cancelled: () => !active(),
        authorized: authorized,
      );
      if (!active()) return;
      _failures = response.errors.length;
      final matches = response.matches
          .where(
            (item) =>
                identical(approved[item.source.id], item.source) &&
                item.source.base.origin == item.book.url.origin,
          )
          .take(512)
          .toList();
      final order = matches.isEmpty
          ? const <int>[]
          : await widget.catalog.rankSimilar(
              title: _title,
              sourceId: _sourceId,
              originalUrl: widget.suggestion == null ? page.originalUrl : null,
              sourceIds: approved.keys.toList(growable: false),
              options: widget.options,
              matches: [
                for (final match in matches)
                  (
                    sourceId: match.source.id,
                    url: match.book.url.toString(),
                    title: match.book.title,
                  ),
              ],
            );
      if (!active()) return;
      _results = [
        for (final index in order.toSet())
          if (index >= 0 && index < matches.length) matches[index],
      ];
    } catch (_) {
      if (active()) _failed = true;
    } finally {
      if (mounted && request == _revision) {
        setState(() => _searching = false);
      }
    }
  }

  Future<void> _open(BookMatch match) async {
    if (!_current || !(_results?.contains(match) ?? false)) return;
    try {
      final existing = await page.service.library.linkedCatalog(
        match.source.id,
        match.book.url,
      );
      if (!mounted || !_current) return;
      if (existing != null) {
        await openLibraryBook(
          context,
          book: existing.book,
          library: page.service.library,
          settings: page.settings,
          stillCurrent: () => _current,
        );
        if (mounted && _current) page.onReturn();
        return;
      }
    } catch (_) {}
    if (!mounted || !_current) return;
    var changed = false;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => DetailsPage(
          match: match,
          onSave: (source, details, selection, {existing}) async {
            if (!_allowed ||
                !_targets.every(_eligible) ||
                !identical(source, match.source)) {
              throw const SourceFailure(SourceIssue.changed);
            }
            await page.onSave!(source, details, selection, existing: existing);
            changed = true;
          },
          fromSearch: true,
        ),
      ),
    );
    if (_current && changed) page.onReturn();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(s.similarOnline)),
      body: SafeArea(
        child: !_allowed
            ? Center(child: Text(s.catalogChanged))
            : _loading
            ? const Center(child: LoadingSpinner.page())
            : _targets.isEmpty || _terms.isEmpty
            ? Center(
                child: Text(
                  _failed ? s.similarOnlineFailed : s.similarOnlineEmpty,
                ),
              )
            : ListView(
                padding: const EdgeInsets.all(Space.page),
                children: [
                  Text(_title, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: Space.sm),
                  Text(s.similarOnlineHint),
                  const SizedBox(height: Space.md),
                  Wrap(
                    spacing: Space.sm,
                    children: [
                      for (final term in _terms)
                        ChoiceChip(
                          label: Text(term, softWrap: true),
                          selected: _term == term,
                          onSelected: _searching
                              ? null
                              : (selected) {
                                  if (!selected) return;
                                  setState(() {
                                    _term = term;
                                    _results = null;
                                    _failed = false;
                                    _failures = 0;
                                  });
                                },
                        ),
                    ],
                  ),
                  for (final entry in _targets)
                    ListTile(
                      title: Text(entry.source.name),
                      subtitle: Text(
                        [
                          entry.source.id,
                          ...entry.source.effectiveOrigins,
                        ].join('\n'),
                        textDirection: TextDirection.ltr,
                      ),
                    ),
                  Text(_term!, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: Space.sm),
                  if (_searching) ...[
                    const LoadingBar(),
                    TextButton(
                      onPressed: () => setState(() {
                        _revision++;
                        _searching = false;
                        _failures = 0;
                      }),
                      child: Text(s.cancel),
                    ),
                  ] else
                    FilledButton.icon(
                      key: const Key('similar-source-confirm'),
                      onPressed: _search,
                      icon: const Icon(Icons.search),
                      label: Text(s.search),
                    ),
                  if (_failed) Text(s.similarOnlineFailed),
                  if (_results case final matches?) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        s.similarOnlineStatus(matches.length, _failures),
                      ),
                    ),
                    for (final match in matches)
                      ListTile(
                        title: Text(
                          match.book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(match.source.name),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _open(match),
                      ),
                  ],
                ],
              ),
      ),
    );
  }
}
