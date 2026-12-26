part of 'plugins_page.dart';

class _RepositoryPage extends StatefulWidget {
  const _RepositoryPage({required this.controller, this.source});
  final PluginController controller;
  final String? source;
  @override
  State<_RepositoryPage> createState() => _RepositoryPageState();
}

class _RepositoryPageState extends State<_RepositoryPage> {
  PluginController get controller => widget.controller;
  final _address = TextEditingController();
  List<String> _saved = const [];
  String? _source;
  List<PluginOffer>? _catalog;
  PluginKind? _kind;
  bool _busy = false;
  String _query = '';
  PluginIssue? _error;

  @override
  void initState() {
    super.initState();
    final source = widget.source;
    if (source != null) {
      // The reader explicitly tapped Check for updates on this repository.
      _address.text = source;
      _load();
    } else {
      _repositories();
    }
  }

  Future<void> _repositories() async {
    final saved = {
      for (final item in controller.library!.installed) ?item.repositoryUrl,
    };
    try {
      saved.addAll(await controller.store.repositories());
    } on PluginFailure {
      // Manual URLs and the installed packages still work offline.
    }
    if (!mounted || _busy || _catalog != null) return;
    if (_address.text.isEmpty && saved.length == 1) {
      _address.text = saved.single;
    }
    setState(() => _saved = saved.toList());
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_busy) return;
    final address = _address.text.trim();
    if (address.isEmpty) {
      setState(() => _error = PluginIssue.invalid);
      return;
    }
    setState(() {
      _source = address;
      _busy = true;
      _error = null;
    });
    try {
      final results = await controller.store.catalog(address);
      if (!mounted) return;
      _catalog = results;
      if (_kind != null && !results.any((row) => row.kind == _kind)) {
        _kind = null;
      }
    } on PluginFailure catch (error) {
      _error = error.issue;
      _catalog = null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install(PluginOffer offer) => _edit(
    (revision) => _review(context, controller, offer, revision, url: _source),
  );

  Future<void> _upgrade(List<PluginOffer> offers) => _edit((revision) async {
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final store = controller.store;
    final url = _source!;
    final approved = await sheet<bool>(
      context,
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: Space.sheet,
              itemCount: offers.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        store is ReviewedPluginStore
                            ? s.pluginPreviewFetch
                            : s.pluginBatch,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(_source!, textDirection: TextDirection.ltr),
                    ],
                  );
                }
                final row = offers[index - 1];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(row.name),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(row.subtitle(s)),
                      Text(s.pluginSize(row.size.toString())),
                      Text(
                        row.sha256,
                        textDirection: TextDirection.ltr,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: Space.gutter,
            child: OverflowBar(
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(s.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    store is ReviewedPluginStore ? s.pluginReview : s.updateAll,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (approved != true ||
        !mounted ||
        security?.sealed == true ||
        session != security?.coverSession) {
      return;
    }
    if (revision != controller.library?.revision) {
      throw const PluginFailure(PluginIssue.stale);
    }
    bool current() =>
        mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        security?.sealed != true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        session == security?.coverSession &&
        url == _source &&
        revision == controller.library?.revision;
    if (store is ReviewedPluginStore) {
      final packages = <PluginInstallEntry>[];
      for (final offer in offers) {
        if (!current()) return;
        final plan = await store.previewInstall(
          url,
          offer,
          revision,
          approved: current,
        );
        if (plan.packages.length != 1 ||
            plan.packages.single.dependencies.isNotEmpty ||
            plan.packages.single.action != PluginInstallAction.upgrade) {
          throw const PluginFailure(PluginIssue.individualRequired);
        }
        packages.add(plan.packages.single);
      }
      if (!mounted || !current()) return;
      final accepted = await _confirmPackages(
        context,
        controller,
        url,
        packages,
        roots: offers.map((entry) => entry.id).toSet(),
        action: s.updateAll,
        bulk: true,
      );
      if (!accepted || !current()) return;
    }
    final PluginLibrary updated;
    try {
      updated = await store.upgrade(url, [
        for (final item in offers) item.sha256,
      ], revision);
    } on PluginFailure catch (failure) {
      if (store is ReviewedPluginStore &&
          failure.issue == PluginIssue.conflict) {
        throw const PluginFailure(PluginIssue.individualRequired);
      }
      rethrow;
    }
    controller.accept(updated);
    if (mounted &&
        security?.sealed != true &&
        session == security?.coverSession) {
      notify(context, context.l10n.pluginUpdated);
    }
  });

  Future<void> _edit(Future<void> Function(int) operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation(controller.library!.revision);
    } on PluginFailure catch (error) {
      if (error.issue == PluginIssue.stale) await controller.restore();
      if (mounted && SecurityScope.maybeOf(context)?.sealed != true) {
        notify(context, error.issue.message(context.l10n));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final catalog = _catalog;
    final installed = {
      if (catalog?.isNotEmpty == true)
        for (final p in controller.library!.installed) p.info.id: p,
    };
    // Check for retired packages in the same pass as updates. Filtering the
    // visible list must not affect the whole-repository review.
    final missing = <String>{
      if (widget.source == _source)
        for (final p in installed.values)
          if (p.repositoryUrl == _source) p.info.id,
    };
    final checkingInstalled = missing.isNotEmpty;
    final updates = <String, PluginOffer>{};
    for (final row in catalog ?? const <PluginOffer>[]) {
      if (missing.isNotEmpty) missing.remove(row.id);
      final prior = installed[row.id];
      if (prior != null &&
          prior.repositoryUrl == _source &&
          prior.info.sameKind(row) &&
          prior.info.version < row.version) {
        updates[row.id] = row;
      }
    }
    final filtered = _kind == null && _query.isEmpty
        ? catalog
        : catalog
              ?.where(
                (info) =>
                    (_kind == null || _kind == info.kind) &&
                    (_query.isEmpty ||
                        info.name.toLowerCase().contains(_query) ||
                        info.id.toLowerCase().contains(_query)),
              )
              .toList(growable: false);
    return Scaffold(
      appBar: AppBar(
        title: Text(s.pluginBrowse),
        actions: [
          if (updates.isNotEmpty)
            IconButton(
              tooltip: s.updateAll,
              icon: const Icon(Icons.system_update_alt_rounded),
              onPressed: _busy ? null : () => _upgrade(updates.values.toList()),
            ),
          if (catalog != null)
            IconButton(
              tooltip: s.refresh,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _busy ? null : _load,
            ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              children: [
                if (_busy && ModalRoute.isCurrentOf(context) == true)
                  const LinearProgressIndicator(),
                Expanded(
                  child: ListView.builder(
                    padding: Space.sheet,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: 1 + (filtered?.length ?? 0),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        if (catalog == null) return _entry(s);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.public_rounded),
                              title: Text(
                                _source!,
                                textDirection: TextDirection.ltr,
                              ),
                              trailing: const Icon(Icons.edit_outlined),
                              onTap: _busy
                                  ? null
                                  : () {
                                      setState(() {
                                        _catalog = null;
                                        _kind = null;
                                        _query = '';
                                      });
                                      _repositories();
                                    },
                            ),
                            if (checkingInstalled && updates.isEmpty)
                              Text(
                                missing.isNotEmpty
                                    ? s.pluginMissing
                                    : s.pluginCurrent,
                              ),
                            if (catalog.isEmpty)
                              Text(s.pluginNoCatalog)
                            else ...[
                              TextField(
                                decoration: InputDecoration(
                                  prefixIcon: const Icon(Icons.search_rounded),
                                  labelText: s.search,
                                ),
                                onChanged: (value) {
                                  final term = value.trim().toLowerCase();
                                  if (term != _query) {
                                    setState(() => _query = term);
                                  }
                                },
                              ),
                              const SizedBox(height: Space.sm),
                              Wrap(
                                spacing: Space.sm,
                                children: [
                                  for (final kind in <PluginKind?>{
                                    null,
                                    ...catalog.map((p) => p.kind),
                                  })
                                    ChoiceChip(
                                      label: Text(kind?.label(s) ?? s.all),
                                      selected: _kind == kind,
                                      onSelected: (_) =>
                                          setState(() => _kind = kind),
                                    ),
                                ],
                              ),
                              if (filtered!.isEmpty) Text(s.noResultsFound),
                            ],
                            const SizedBox(height: Space.md),
                          ],
                        );
                      }
                      final row = filtered![index - 1];
                      final prior = installed[row.id];
                      final update = updates.containsKey(row.id);
                      return Padding(
                        key: ValueKey(row.id),
                        padding: const EdgeInsets.only(bottom: Space.sm),
                        child: SettingsGroup(
                          children: [
                            ListTile(
                              leading: Icon(row.kind.icon),
                              title: Text(row.name),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(row.subtitle(s)),
                                  Text(row.description),
                                  if (prior != null)
                                    Text(
                                      update ? s.update : s.installed,
                                      style: TextStyle(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                      ),
                                    ),
                                ],
                              ),
                              trailing: Icon(
                                prior == null || update
                                    ? Icons.download_outlined
                                    : Icons.check_circle_outline,
                              ),
                              onTap: _busy ? null : () => _install(row),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _entry(AppStrings s) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(s.pluginRepoHint),
      const SizedBox(height: Space.lg),
      TextField(
        controller: _address,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        textDirection: TextDirection.ltr,
        onSubmitted: (_) => _load(),
        decoration: InputDecoration(
          labelText: s.sourceInstallUrl,
          hintText: s.sourceInstallExample,
          prefixIcon: const Icon(Icons.link_rounded),
        ),
      ),
      if (_error case final issue?)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: Text(
            issue.message(s),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      const SizedBox(height: Space.lg),
      FilledButton.icon(
        onPressed: _busy ? null : _load,
        icon: const Icon(Icons.travel_explore_outlined),
        label: Text(s.sourceInstallReview),
      ),
      if (_saved.length > 1)
        for (final url in _saved)
          ListTile(
            enabled: !_busy,
            leading: const Icon(Icons.bookmarks_outlined),
            title: Text(url, textDirection: TextDirection.ltr),
            onTap: () => _address.text = url,
          ),
    ],
  );
}
