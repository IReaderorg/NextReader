part of 'source_discovery.dart';

class _DiscoveryResults extends StatefulWidget {
  const _DiscoveryResults({
    required this.host,
    required this.section,
    required this.onSave,
    this.bookUrl,
    this.target,
    this.title,
  });

  final _DiscoveryHost host;
  final DiscoveryOption section;
  final SaveSelection onSave;
  final Uri? bookUrl;
  final String? target, title;

  @override
  State<_DiscoveryResults> createState() => _DiscoveryResultsState();
}

class _DiscoveryResultsState extends State<_DiscoveryResults> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _history = <DiscoveryRequest>[];
  late final StreamSubscription<void> _changes;
  SecurityController? _security;
  ReadingPreferences? _reading;
  int? _session;
  bool? _private;
  bool _ready = false, _expired = false;
  int _revision = 0;
  DiscoverySelection _filters = defaultDiscoverySelection;
  DiscoveryQuery? _query;
  DiscoveryPage? _page;
  SourceIssue? _issue;

  _DiscoveryHost get _host => widget.host;
  bool get _authorized =>
      mounted &&
      !_expired &&
      _host.allowed &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      _reading?.incognito == _private;
  bool get _current => _authorized && ModalRoute.of(context)?.isCurrent == true;
  bool get _filtered =>
      _filters.include.isNotEmpty ||
      _filters.exclude.isNotEmpty ||
      _filters.sort != null ||
      _filters.variant != null ||
      _filters.preferredEdition != null;
  DiscoveryOption? _section(String kind) =>
      _host.schema.sections.where((row) => row.kind == kind).singleOrNull;

  @override
  void initState() {
    super.initState();
    _changes = _host.registry.changes.listen((_) => _guard());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    if (!_ready) {
      _ready = true;
      _security = security?..addListener(_guard);
      _reading = reading?..addListener(_guard);
      _session = security?.coverSession;
      _private = reading?.incognito;
      if (!widget.section.needsQuery) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_current && _history.isEmpty) _submit(widget.section);
        });
      }
    } else if (security != _security || reading != _reading) {
      _expire();
    }
  }

  void _guard() {
    if (mounted && !_authorized) _expire();
  }

  void _expire() {
    if (_expired) return;
    _stop();
    setState(() {
      _expired = true;
      _input.clear();
      _page = null;
      _history.clear();
    });
  }

  void _stop() {
    _revision++;
    final active = _query;
    _query = null;
    if (active == null) return;
    // The local generation is closed even when the host already finished.
    unawaited(active.cancel().catchError((Object _) {}));
  }

  @override
  void dispose() {
    _stop();
    _changes.cancel();
    _reading?.removeListener(_guard);
    _security?.removeListener(_guard);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _edited() {
    if (_history.isEmpty && _issue == null) return;
    _stop();
    setState(() {
      _page = null;
      _issue = null;
      _history.clear();
    });
  }

  void _submit(DiscoveryOption section) {
    if (!_current) return;
    final query = section.needsQuery ? _input.text.trim() : null;
    if (query != null &&
        (query.isEmpty ||
            query.length > (section.kind == 'directLink' ? 4096 : 256))) {
      setState(() => _issue = SourceIssue.catalogInvalid);
      return;
    }
    FocusScope.of(context).unfocus();
    _history
      ..clear()
      ..add((
        section: section.key,
        query: query,
        bookUrl: widget.bookUrl,
        target: widget.target,
        selection: _filters,
        cursor: null,
      ));
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!_current || _history.isEmpty) return;
    _stop();
    final revision = _revision;
    bool approved() => revision == _revision && _authorized;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    try {
      final operation = _host.backend.discover(
        _host.source,
        _history.last,
        approved: approved,
      );
      setState(() {
        _page = null;
        _issue = null;
        _query = operation;
      });
      final page = await operation.result;
      if (approved()) _page = page;
    } catch (error) {
      if (approved()) _issue = SourceFailure.reason(error);
    } finally {
      if (mounted && revision == _revision) setState(() => _query = null);
    }
  }

  void _next(String cursor) {
    if (!_current || _query != null || _history.isEmpty) return;
    final prior = _history.last;
    _history.add((
      section: prior.section,
      query: prior.query,
      bookUrl: prior.bookUrl,
      target: prior.target,
      selection: prior.selection,
      cursor: cursor,
    ));
    unawaited(_load());
  }

  void _refresh() {
    if (_query == null && _current && _history.isNotEmpty) unawaited(_load());
  }

  void _previous() {
    if (!_current || _history.length < 2 || _query != null) return;
    _history.removeLast();
    unawaited(_load());
  }

  Future<void> _chooseFilters() async {
    if (!_current) return;
    final selected = await sheet<DiscoverySelection>(
      context,
      sourceAccess(
        _host.registry,
        _host.source.adult,
        (_) => _DiscoveryFilters(_host.schema, _filters),
      ),
    );
    if (selected == null || !_current) return;
    setState(() => _filters = selected);
    // A user may set filters before entering a private search. Apply does not
    // submit an edited draft that has never been sent.
    if (!widget.section.needsQuery || _history.isNotEmpty) {
      _submit(widget.section);
    }
  }

  void _action(DiscoveryAction action) {
    final section = _host.target(action);
    if (!_current || section == null) return;
    final host = _host;
    final save = widget.onSave;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => sourceAccess(
          host.registry,
          host.source.adult,
          (_) => _DiscoveryResults(
            host: host,
            section: section,
            title: action.label,
            target: action.target,
            bookUrl: action.bookUrl,
            onSave: save,
          ),
        ),
      ),
    );
  }

  Future<void> _details(DiscoveryItem item) async {
    if (!_current) return;
    final host = _host;
    final save = widget.onSave;
    final submitted = _history.last;
    final fromSearch = host.schema.sections.any(
      (row) =>
          row.key == submitted.section &&
          (row.kind == 'search' || row.kind == 'externalId'),
    );
    if (item.chapterUrl == null &&
        await DownloadScope.openLinkedBook(
          context,
          host.source.id,
          item.book.url,
          stillCurrent: () => _current,
        )) {
      return;
    }
    if (!mounted || !_current) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => sourceAccess(
          host.registry,
          host.source.adult,
          (_) => DetailsPage(
            match: (source: host.source, book: item.book),
            fromSearch: fromSearch,
            onSave: save,
            chapterUrl: item.chapterUrl,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final authorized = _authorized;
    final page = _page;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          authorized ? widget.title ?? widget.section.label : s.sourceDiscover,
        ),
        actions: [
          if (authorized)
            SourceRefreshButton(
              onPressed: _query == null && _history.isNotEmpty
                  ? _refresh
                  : null,
            ),
          if (authorized && _host.filtered)
            IconButton(
              tooltip: s.filterAndSort,
              onPressed: _query == null ? _chooseFilters : null,
              icon: Icon(
                _filtered
                    ? Icons.filter_alt_rounded
                    : Icons.filter_list_rounded,
              ),
            ),
        ],
      ),
      body: SourceBody(
        child: !authorized
            ? Center(child: SourceMessage(s.catalogChanged))
            : ListView.builder(
                controller: _scroll,
                padding: Space.sheet,
                itemCount: (page?.items.length ?? 0) + 2,
                itemBuilder: (context, index) {
                  if (index == 0) return _header(context);
                  if (page == null || index > page.items.length) {
                    return _footer(context);
                  }
                  return _result(context, page.items[index - 1]);
                },
              ),
      ),
    );
  }

  Widget _search(BuildContext context) {
    final s = context.l10n;
    final section = widget.section;
    final suggest = section.kind == 'search' ? _section('suggest') : null;
    final label = switch (section.kind) {
      'directLink' => s.sourceDiscoverLink,
      'externalId' => s.sourceDiscoverId,
      'suggest' => s.sourceDiscoverSuggest,
      _ => s.sourceDiscoverQuick,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _input,
          autofocus: _history.isEmpty,
          maxLength: section.kind == 'directLink' ? 4096 : 256,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          keyboardType: section.kind == 'directLink'
              ? TextInputType.url
              : TextInputType.text,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: label,
            helperMaxLines: 4,
            helperText: switch (section.kind) {
              'directLink' => s.sourceDiscoverLinkHint,
              'externalId' => s.sourceDiscoverIdHint,
              _ => null,
            },
            suffixIcon: IconButton(
              tooltip: s.clearSearch,
              onPressed: () {
                _input.clear();
                _edited();
              },
              icon: const Icon(Icons.close),
            ),
          ),
          onChanged: (_) => _edited(),
          onSubmitted: (_) => _submit(section),
        ),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            FilledButton.tonalIcon(
              onPressed: _query == null ? () => _submit(section) : null,
              label: Text(label),
              icon: Icon(_icon(section.kind)),
            ),
            if (suggest != null)
              TextButton(
                onPressed: _query == null ? () => _submit(suggest) : null,
                child: Text(s.sourceDiscoverSuggest),
              ),
          ],
        ),
        const SizedBox(height: Space.md),
      ],
    );
  }

  Widget _header(BuildContext context) {
    final s = context.l10n;
    final issue = _issue;
    final page = _page;
    final actions = page?.actions
        .where((row) => _host.target(row) != null)
        .toList();
    final suggestions =
        widget.section.kind == 'search' || widget.section.kind == 'suggest'
        ? page?.suggestions ?? const <String>[]
        : const <String>[];
    final search = widget.section.kind == 'search'
        ? widget.section
        : _section('search');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_host.source.name, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: Space.md),
        if (widget.section.needsQuery) _search(context),
        if (_query != null) ...[
          LinearProgressIndicator(semanticsLabel: s.loading),
          TextButton(
            onPressed: () {
              _stop();
              setState(() => _issue = SourceIssue.cancelled);
            },
            child: Text(s.cancel),
          ),
        ] else if (issue == SourceIssue.catalogInvalid)
          SourceMessage(s.sourceDiscoverInvalid, icon: Icons.info_outline)
        else if (issue != null)
          SourceRecovery(
            issue: issue,
            source: _host.source,
            registry: _host.registry,
            retry: _refresh,
          )
        else if (page == null)
          Text(s.sourceDiscoverHint)
        else ...[
          if (suggestions.isNotEmpty) ...[
            SectionHeader(s.sourceDiscoverSuggestions),
            for (final suggestion in suggestions)
              ListTile(
                leading: Icon(
                  search == null ? Icons.edit_outlined : Icons.search,
                ),
                title: Text(suggestion),
                onTap: () {
                  _input.text = suggestion;
                  _edited();
                  if (search != null) _submit(search);
                },
              ),
          ],
          if (actions != null && actions.isNotEmpty) ...[
            SectionHeader(s.sourceDiscoverActions),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final action in actions)
                  ActionChip(
                    label: Text(action.label),
                    onPressed: () => _action(action),
                  ),
              ],
            ),
            const SizedBox(height: Space.md),
          ],
          if (suggestions.isEmpty &&
              page.items.isEmpty &&
              (actions?.isEmpty ?? true))
            SourceMessage(
              s.sourceDiscoverEmpty,
              icon: Icons.search_off_rounded,
            ),
        ],
      ],
    );
  }

  Widget _result(BuildContext context, DiscoveryItem item) {
    final s = context.l10n;
    final local = MaterialLocalizations.of(context);
    final relation = switch (item.relation) {
      'adaptation' => s.sourceRelationAdaptation,
      'sequel' => s.sourceRelationSequel,
      'prequel' => s.sourceRelationPrequel,
      'spinOff' => s.sourceRelationSpinOff,
      'alternateVersion' => s.sourceRelationAlternative,
      'translation' => s.sourceRelationTranslation,
      'sideStory' => s.sourceRelationSideStory,
      'remake' => s.sourceRelationRemake,
      'original' => s.sourceRelationOriginal,
      'franchise' => s.sourceRelationFranchise,
      _ => null,
    };
    final edition =
        _host.schema.editions
            .where((option) => option.key == item.edition)
            .firstOrNull
            ?.label ??
        item.edition;
    final metadata = [
      if (item.position case final position?) '#${s.formatNumber(position)}',
      ?relation,
      ?edition,
      if (item.releaseAt case final date?)
        [
          local.formatMediumDate(date),
          local.formatTimeOfDay(
            TimeOfDay.fromDateTime(date),
            alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
          ),
        ].join(' · '),
    ];
    return BookTile(
      title: item.book.title,
      author: item.book.author,
      layout: ShelfLayout.list,
      cover: CatalogCover(source: _host.source, book: item.book.url),
      badges: metadata.isEmpty && item.summary == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (metadata.isNotEmpty)
                  Text(
                    metadata.join(' · '),
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                if (item.summary case final summary?)
                  Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
              ],
            ),
      trailing: item.chapterUrl == null
          ? null
          : Icon(
              Icons.menu_book_outlined,
              semanticLabel: s.sourceDiscoverSelected,
            ),
      onTap: () => _details(item),
    );
  }

  Widget _footer(BuildContext context) {
    final s = context.l10n;
    final next = _page?.nextCursor;
    return Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      children: [
        if (_history.length > 1)
          TextButton(
            onPressed: _query == null ? _previous : null,
            child: Text(s.sourceDiscoverPrevious),
          ),
        if (next != null &&
            next.isNotEmpty &&
            !_history.any((row) => row.cursor == next))
          FilledButton.tonal(
            onPressed: () => _next(next),
            child: Text(s.sourceDiscoverMore),
          ),
      ],
    );
  }
}
