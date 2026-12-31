import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart' show notify, sheet;
import '../../../design/motion.dart' show LoadingBar, LoadingSpinner;
import '../../translation/translation.dart'
    show catalogSession, CatalogTranslationStatus;
import '../../../design/navigation.dart';
import '../../../design/reader_tabs.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../library/domain/library.dart' show Book;
import '../../library/domain/shelf/shelf_media.dart';
import '../../library/domain/shelf/shelf_view.dart';
import '../../library/presentation/book_cover.dart' show BookCover;
import '../../library/presentation/book_lookup.dart';
import '../../library/presentation/book_tile.dart';
import '../../library/presentation/book_viewport.dart';
import '../../library/presentation/library_media.dart' show LibraryMediaView;
import '../../library/presentation/library_modes.dart' show LibraryModeLabel;
import '../../library/presentation/open_library_book.dart';
import '../../library/presentation/shelf_pages.dart';
import '../../preferences/presentation/library_display.dart';
import '../../security/security_controller.dart';
import '../domain/browse_feed.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_discovery.dart';
import '../domain/use_cases.dart';
import 'browse_filters.dart';
import 'details_page.dart';
import 'catalog_cover.dart';
import 'saved_media.dart' show SavedMediaShelf;
import 'shared.dart';
import 'source_discovery.dart';
import 'source_recovery.dart';
import 'source_settings_page.dart';
import 'source_site.dart';

part 'global_search.dart';
part 'global_library_results.dart';

List<Source> searchableSources(SourceRegistry registry) => [
  for (final entry in registry.entries)
    if (entry.enabled && entry.source.canSearch) entry.source,
];

Future<void> showSourceSearch(
  BuildContext context, {
  required SourceRegistry registry,
  required SaveSelection onSave,
  bool Function()? stillCurrent,
  String? initialQuery,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final route = ModalRoute.of(context);
  bool active() =>
      security?.sealed != true && security?.coverSession == session;
  bool current() =>
      route?.isCurrent == true && active() && stillCurrent?.call() != false;
  try {
    await registry.load();
  } catch (_) {
    if (context.mounted && current()) {
      notify(context, context.l10n.sourceHubLoadFailed);
    }
    return;
  }
  if (!context.mounted ||
      !current() ||
      !identical(security, SecurityScope.maybeOf(context))) {
    return;
  }
  final sources = searchableSources(registry);
  if (sources.isEmpty) {
    notify(context, context.l10n.sourceHubNoSearch);
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (context) {
        final owner = SecurityScope.maybeOf(context);
        final prefill =
            initialQuery != null && identical(owner, security) && active();
        return BrowsePage(
          key: ValueKey(prefill),
          sources: sources,
          onSave: onSave,
          searchOnly: true,
          draft: prefill ? (text: initialQuery, active: active) : null,
        );
      },
    ),
  );
}

class BrowsePage extends StatelessWidget {
  const BrowsePage({
    super.key,
    required this.sources,
    required this.onSave,
    this.searchOnly = false,
    this.draft,
  }) : _includeLibrary = false;

  const BrowsePage.global({super.key, required this.onSave})
    : sources = const [],
      draft = null,
      searchOnly = true,
      _includeLibrary = true;

  final bool _includeLibrary;
  final bool searchOnly;
  final ({String text, bool Function() active})? draft;
  final List<Source> sources;
  final SaveSelection onSave;

  @override
  Widget build(BuildContext context) => _includeLibrary
      ? _GlobalSearch(onSave: onSave)
      : _SourceBrowse(
          sources: sources,
          onSave: onSave,
          searchOnly: searchOnly,
          draft: draft,
        );
}

abstract class _CatalogPage extends StatefulWidget {
  const _CatalogPage({required this.onSave});

  final SaveSelection onSave;
}

class _SourceBrowse extends _CatalogPage {
  const _SourceBrowse({
    required super.onSave,
    required this.sources,
    required this.searchOnly,
    required this.draft,
  });

  final List<Source> sources;
  final bool searchOnly;
  final ({String text, bool Function() active})? draft;

  @override
  State<_SourceBrowse> createState() => _BrowsePageState();
}

class _BrowsePageState extends _CatalogState<_SourceBrowse> {
  // Only an explicit submission sends the editable title to the sources.
  late final _input = TextEditingController(
    text: widget.draft?.text.characters
        .take(HomeToolbar.maxSearchLength)
        .toString(),
  );
  final _scroll = ScrollController();
  late final BrowseFeed _feed;
  late final Map<String, InstalledSource?> _installations;
  late final StreamSubscription<void> _changes;
  late bool _searching;
  @override
  bool _expired = false;
  int _catalogRequest = 0;

  void _permissionChanged() {
    if (!mounted || _expired) return;
    setState(() {});
  }

  Future<void> _translate(int request, int start) async {
    final session = catalogSession.value;
    if (session == null || !session.titles || start >= _feed.matches.length) {
      return;
    }
    bool current() =>
        mounted &&
        !_expired &&
        request == _catalogRequest &&
        identical(catalogSession.value, session) &&
        widget.sources.every(_allowed);
    if (!current()) return;
    final titles = _feed.matches
        .skip(start)
        .where((match) => !match.source.adult)
        .map((match) => match.book.title);
    try {
      await session.loadTitles(titles, current);
      if (current()) setState(() {});
    } catch (_) {
      if (mounted &&
          !_expired &&
          request == _catalogRequest &&
          ModalRoute.of(context)?.isCurrent == true) {
        notify(context, context.l10n.catalogTextFailed);
      }
    }
  }

  ShelfLayout? _localLayout;
  String? _resultSource;
  @override
  bool get _fromSearch => _feed.query.isNotEmpty;
  @override
  bool get _globalSearch => widget.searchOnly || widget.sources.length > 1;

  @override
  void initState() {
    super.initState();
    catalogSession.addListener(_permissionChanged);
    // Reinstalling a module can reuse the Source object. Only the original
    // installation owns this feed, its pending pages and any retry.
    _installations = {
      for (final source in widget.sources)
        source.id: _downloads.registry.find(source.id),
    };
    _feed = BrowseFeed(
      widget.sources,
      FindBooks(_downloads.catalog),
      authorized: _allowed,
      searchOnly: widget.searchOnly,
    );
    _searching = !_feed.canBrowse;
    _scroll.addListener(_more);
    _changes = _downloads.registry.changes.listen((_) {
      if (mounted && !widget.sources.every(_allowed)) {
        _feed.close();
        setState(() => _expired = true);
      }
    });
    if (widget.sources.any((source) => source.extractorOnly)) {
      _feed.close();
      _expired = true;
    } else {
      _load(initial: true);
    }
  }

  @override
  bool _allowed(Source source) {
    if (!mounted || widget.draft?.active() == false) return false;
    final item = _downloads.registry.find(source.id);
    return item != null &&
        item.enabled &&
        identical(item, _installations[source.id]) &&
        identical(item.source, source);
  }

  @override
  void dispose() {
    catalogSession.removeListener(_permissionChanged);
    _changes.cancel();
    _feed.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _more() {
    if (!mounted ||
        _resultSource != null ||
        _expired ||
        !_scroll.hasClients ||
        _feed.loading ||
        !_feed.more ||
        _feed.errors.isNotEmpty ||
        _feed.waitingForQuery) {
      return;
    }
    if (_scroll.position.extentAfter < 180) _load();
  }

  bool get _canRefresh =>
      !_expired &&
      !_feed.loading &&
      !_feed.waitingForQuery &&
      (widget.sources.length == 1 ||
          _feed.errors.every((problem) => problem.issue.canRetry));

  bool get _canResume =>
      mounted &&
      _canRefresh &&
      widget.sources.every(_allowed) &&
      ModalRoute.isCurrentOf(context) == true &&
      SecurityScope.maybeOf(context)?.sealed != true;

  Future<void> _refresh() async {
    if (!_canResume) return;
    // The input can contain a new, private draft. Only repeat the submitted
    // query. BrowseFeed retains its order and filters on a query-only restart.
    await _load(query: _feed.query, keepSource: true);
  }

  Future<void> _retryPage() async {
    if (!_canResume ||
        widget.sources.length != 1 ||
        !_feed.more ||
        _feed.errors.isEmpty) {
      return;
    }
    // A failed single-source read leaves the feed on the failed page.
    // Continue that cursor with its submitted query, order and filters.
    await _load();
  }

  Future<void> _load({
    bool initial = false,
    bool keepSource = false,
    String? query,
    SourceOrder? order,
    Map<String, String>? filters,
  }) async {
    final replacing = query != null || order != null || filters != null;
    if (replacing) {
      _catalogRequest++;
      if (!keepSource) _resultSource = null;
    }
    final request = _catalogRequest;
    final start = replacing ? 0 : _feed.matches.length;
    final task = replacing
        ? _feed.restart(query: query ?? '', order: order, filters: filters)
        : _feed.load();
    if (replacing && _scroll.hasClients) _scroll.jumpTo(0);
    if (!initial) setState(() {});
    await task;
    if (!mounted || _expired || request != _catalogRequest) return;
    setState(() {});
    unawaited(_translate(request, start));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _scroll.hasClients &&
          _scroll.position.maxScrollExtent == 0) {
        _more();
      }
    });
  }

  void _submit(String query) {
    if (!mounted || _expired || widget.draft?.active() == false) return;
    FocusScope.of(context).unfocus();
    _load(query: query);
  }

  void _close() {
    if (!_feed.canBrowse) {
      Navigator.maybePop(context);
      return;
    }
    _searching = false;
    _input.clear();
    _load(query: '');
  }

  Future<void> _layout(ShelfLayout next) async {
    final settings = ReadingScope.maybeOf(context);
    if (settings == null) {
      setState(() => _localLayout = next);
      return;
    }
    try {
      await settings.saveBrowseLayout(next);
    } catch (_) {
      if (mounted) notify(context, context.l10n.catalogLayoutFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_expired &&
        widget.sources.any((s) => !_downloads.registry.allows(s.adult))) {
      return const ClosedSource();
    }
    final strings = context.l10n;
    final settings = ReadingScope.maybeOf(context);
    final layout =
        settings?.browseLayout ?? _localLayout ?? ShelfLayout.compact;
    final orders = _globalSearch
        ? const <SourceOrder>[]
        : widget.sources.single.orders;
    final title = _globalSearch
        ? strings.sourceHubSearchAll
        : widget.sources.single.name;
    final refresh = SourceRefreshButton(
      onPressed: _canRefresh ? _refresh : null,
    );
    final hasDiscovery =
        !_globalSearch &&
        !widget.sources.single.extractorOnly &&
        _downloads.registry.repository is SourceDiscovery &&
        widget.sources.single.sha256.isNotEmpty;
    void openSettings() => Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SourceSettingsPage(
          source: widget.sources.single,
          registry: _downloads.registry,
        ),
      ),
    );
    Future<void> showLayoutPicker() async {
      final chosen = await sheet<ShelfLayout>(
        context,
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: Space.md),
            child: RadioGroup<ShelfLayout>(
              groupValue: layout,
              onChanged: (value) {
                if (value != null) Navigator.of(context).pop(value);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SectionHeader(strings.layout),
                  for (final style in ShelfLayout.values)
                    RadioListTile<ShelfLayout>(
                      value: style,
                      title: Text(style.title(strings)),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      if (chosen != null && mounted) await _layout(chosen);
    }

    return PopScope(
      canPop: !_searching || !_feed.canBrowse || _expired,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && mounted) _close();
      },
      child: Scaffold(
        floatingActionButton: !_expired && !_globalSearch && orders.isNotEmpty
            ? FloatingActionButton.extended(
                onPressed: _showFilterSheet,
                icon: Icon(
                  _feed.filters.isEmpty
                      ? Icons.filter_list_rounded
                      : Icons.filter_alt_rounded,
                ),
                label: Text(strings.filter),
              )
            : null,
        body: SourceBody(
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, bounds) {
                  final compactToolbar = bounds.maxWidth < 540;
                  final ultraNarrow = bounds.maxWidth < 360;
                  return Row(
                    children: [
                      Expanded(
                        child: HomeToolbar(
                          title,
                          leading: const BackButton(),
                          hint: strings.search,
                          controller: _input,
                          onClose: _searching && !_expired ? _close : null,
                          onSubmit: _submit,
                          onClear: () {
                            _input.clear();
                            _load(query: '');
                          },
                          actions: _expired
                              ? const []
                              : [
                                  if (!_searching) refresh,
                                  if (_globalSearch ||
                                      widget.sources.single.canSearch)
                                    IconButton(
                                      tooltip: strings.search,
                                      icon: const Icon(Icons.search_rounded),
                                      onPressed: () =>
                                          setState(() => _searching = true),
                                    ),
                                  if (hasDiscovery && !compactToolbar)
                                    SourceDiscoveryEntry(
                                      source: widget.sources.single,
                                      onSave: widget.onSave,
                                    ),
                                  if (!_globalSearch && !ultraNarrow)
                                    SourceSiteButton(
                                      source: widget.sources.single,
                                      registry: _downloads.registry,
                                      retry: _refresh,
                                    ),
                                  if (!_globalSearch && !compactToolbar)
                                    IconButton(
                                      tooltip: strings.sourceReportSettings,
                                      icon: const Icon(Icons.settings_outlined),
                                      onPressed: openSettings,
                                    ),
                                  if (!compactToolbar)
                                    PopupMenuButton<ShelfLayout>(
                                      tooltip: strings.layout,
                                      icon: Icon(
                                        layout == ShelfLayout.list
                                            ? Icons.view_list_rounded
                                            : Icons.grid_view_rounded,
                                      ),
                                      initialValue: layout,
                                      onSelected: _layout,
                                      itemBuilder: (_) => [
                                        for (final style in ShelfLayout.values)
                                          CheckedPopupMenuItem(
                                            value: style,
                                            checked: style == layout,
                                            child: Text(style.title(strings)),
                                          ),
                                      ],
                                    )
                                  else
                                    PopupMenuButton<String>(
                                      tooltip: strings.moreOptions,
                                      icon: const Icon(Icons.more_vert_rounded),
                                      onSelected: (choice) {
                                        switch (choice) {
                                          case 'settings':
                                            openSettings();
                                          case 'layout':
                                            unawaited(showLayoutPicker());
                                        }
                                      },
                                      itemBuilder: (_) => [
                                        if (!_globalSearch && ultraNarrow)
                                          PopupMenuItem<String>(
                                            enabled: false,
                                            child: SourceSiteButton(
                                              source: widget.sources.single,
                                              registry: _downloads.registry,
                                              retry: _refresh,
                                              showLabel: true,
                                            ),
                                          ),
                                        if (!_globalSearch)
                                          PopupMenuItem(
                                            value: 'settings',
                                            child: ListTile(
                                              dense: true,
                                              contentPadding: EdgeInsets.zero,
                                              leading: const Icon(
                                                Icons.settings_outlined,
                                              ),
                                              title: Text(
                                                strings.sourceReportSettings,
                                              ),
                                            ),
                                          ),
                                        PopupMenuItem(
                                          value: 'layout',
                                          child: ListTile(
                                            dense: true,
                                            contentPadding: EdgeInsets.zero,
                                            leading: Icon(
                                              layout == ShelfLayout.list
                                                  ? Icons.view_list_rounded
                                                  : Icons.grid_view_rounded,
                                            ),
                                            title: Text(strings.layout),
                                          ),
                                        ),
                                      ],
                                    ),
                                ],
                        ),
                      ),
                      // HomeToolbar replaces all normal actions with the query.
                      if (_searching && !_expired) refresh,
                    ],
                  );
                },
              ),
              if (!_expired &&
                  !_searching &&
                  widget.sources.any((s) => !s.adult))
                const CatalogTranslationStatus(),
              if (!_expired &&
                  widget.sources.length > 1 &&
                  (_feed.matches.isNotEmpty || _resultSource != null))
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: Space.md),
                  child: Row(
                    children: [
                      _sourceChip(null, strings.readerAllSources),
                      for (final source in widget.sources)
                        if ((_resultSource == source.id ||
                                _feed.forSource(source.id).isNotEmpty) &&
                            _allowed(source))
                          _sourceChip(source.id, source.name),
                    ],
                  ),
                ),
              if (!_expired && !_searching && orders.length > 1)
                DefaultTabController(
                  key: ValueKey(_feed.order),
                  length: orders.length,
                  initialIndex: orders.indexOf(_feed.order!),
                  child: ReaderTabs(
                    tabs: [
                      for (final order in orders)
                        Tab(text: sourceOrderTitle(order, strings)),
                    ],
                    onTap: (index) {
                      if (_feed.order != orders[index]) {
                        _load(order: orders[index]);
                      }
                    },
                  ),
                ),
              Expanded(
                child: _expired
                    ? Center(child: SourceMessage(strings.catalogChanged))
                    : _content(
                        layout,
                        settings?.columnsFor(
                              MediaQuery.orientationOf(context),
                            ) ??
                            0,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showFilterSheet() async {
    final source = widget.sources.single;
    bool current() => mounted && !_expired && _allowed(source);
    if (!current()) return;
    final chosen = await sheet<BrowseSelection>(
      context,
      BrowseFilterSheet(
        source: source,
        catalog: _downloads.catalog,
        registry: _downloads.registry,
        selection: (order: _feed.order, filters: _feed.filters),
        changes: _downloads.registry.changes,
        authorized: current,
      ),
    );
    if (!current() || chosen == null) return;
    if (_feed.order == chosen.order &&
        mapEquals(_feed.filters, chosen.filters)) {
      return;
    }
    await _load(
      query: _feed.query,
      order: chosen.order,
      filters: chosen.filters,
    );
  }

  Widget _content(ShelfLayout layout, int columns) {
    if (_feed.waitingForQuery) {
      final prompt = SourceMessage(
        context.l10n.catalogSearchHint,
        icon: Icons.search,
      );
      if (widget.draft == null) {
        return Center(child: SingleChildScrollView(child: prompt));
      }
      return ListView.builder(
        padding: const EdgeInsets.all(Space.page),
        itemCount: widget.sources.length + 1,
        itemBuilder: (_, index) {
          if (index == 0) {
            return ValueListenableBuilder<TextEditingValue>(
              valueListenable: _input,
              builder: (context, value, _) => value.text.trim().isEmpty
                  ? prompt
                  : FilledButton.icon(
                      onPressed: () => _submit(_input.text),
                      icon: const Icon(Icons.search),
                      label: Text(
                        context.l10n.sourceHubSearchAll,
                        textAlign: TextAlign.center,
                      ),
                    ),
            );
          }
          return Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: Text(
              widget.sources[index - 1].name,
              textAlign: TextAlign.center,
            ),
          );
        },
      );
    }
    final entries = _feed.forSource(_resultSource);
    if (entries.isEmpty && _feed.loading) {
      return const Center(child: LoadingSpinner.page());
    }
    final Widget? footer;
    if (_feed.errors.isNotEmpty &&
        _feed.errors.every((problem) => problem.issue.canRetry)) {
      footer = SourceMessage(
        _feed.errors
            .take(3)
            .map((problem) {
              final reason = problem.issue.label(context.l10n);
              final name = problem.name;
              return name == null
                  ? reason
                  : context.l10n.safeSourceProblem(name, reason);
            })
            .join('\n'),
        retry: widget.sources.length == 1 ? _retryPage : _refresh,
      );
    } else if (_feed.errors.isNotEmpty) {
      // Do not replay a global search against blocked or rate-limited sources.
      footer = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final problem in _feed.errors.take(3))
            SourceRecovery(
              key: widget.sources.length == 1 ? ObjectKey(_feed.errors) : null,
              issue: problem.issue,
              name: problem.name,
              registry: _downloads.registry,
              source: problem.source,
              retry: widget.sources.length == 1 ? _retryPage : null,
            ),
        ],
      );
    } else if (entries.isEmpty) {
      footer = SourceMessage(
        context.l10n.noResultsFound,
        icon: Icons.search_off_rounded,
      );
    } else if (_feed.loading) {
      footer = const LoadingBar();
    } else if (_resultSource != null && _feed.more) {
      footer = TextButton(
        onPressed: () => _load(),
        child: Text(context.l10n.readerLoadMoreSources),
      );
    } else {
      footer = null;
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: BookViewport(
        key: ValueKey((
          _feed.query,
          _feed.order,
          _feed.filters,
          layout,
          _resultSource,
        )),
        controller: _scroll,
        layout: layout,
        columns: columns,
        itemCount: entries.length,
        footer: footer,
        itemBuilder: (context, i, effective) => _tile(entries[i], effective),
      ),
    );
  }

  Widget _sourceChip(String? id, String label) => Padding(
    padding: const EdgeInsetsDirectional.only(end: Space.sm),
    child: ChoiceChip(
      selected: _resultSource == id,
      label: Text(
        context.l10n.readerSourceCount(label, _feed.forSource(id).length),
      ),
      onSelected: (_) {
        if (_resultSource == id || _expired) return;
        setState(() => _resultSource = id);
        if (_scroll.hasClients) _scroll.jumpTo(0);
      },
    ),
  );
}

/// The catalog, title search and reviewed global results share the same
/// details, membership and long-press actions. Local hits never enter here.
abstract class _CatalogState<T extends _CatalogPage> extends State<T> {
  final _saving = <(String, Uri)>{};
  final _saved = <(String, Uri)>{};
  late final SourceLibrary _downloads = DownloadScope.of(context);

  bool get _expired;
  bool get _globalSearch;
  bool get _fromSearch;
  bool _allowed(Source source);
  Object? get _review => null;

  Future<void> _add(BookMatch match) async {
    final key = (match.source.id, match.book.url);
    if (_saving.contains(key) || !_allowed(match.source) || _expired) return;
    if (!_fromSearch &&
        ReadingScope.maybeOf(context)?.onlyUpdateOnFinding == true) {
      notify(context, context.l10n.readerOnlyUpdateHint);
      return;
    }
    final review = _review;
    final selection = catalogSelection(
      context,
      match.source,
      owns: () =>
          identical(review, _review) && !_expired && _allowed(match.source),
    );
    final current = selection.current;
    setState(() => _saving.add(key));
    try {
      final visit = await _downloads.visitCatalog(match);
      if (!current()) return;
      final linked = await visit.lookup();
      if (!mounted || !current()) return;
      if (linked != null) {
        _saved.add(key);
        notify(context, context.l10n.inLibrary);
        return;
      }
      _saved.remove(key);
      final media = !match.source.adult && match.source.mayHaveContent;
      final BookDetails details;
      try {
        details = await visit.loadDetails(selection: selection);
      } catch (error) {
        if (!media ||
            !const {
              SourceIssue.noMatch,
              SourceIssue.unsupportedFormat,
              SourceIssue.illustratedChapter,
            }.contains(SourceFailure.reason(error))) {
          rethrow;
        }
        if (current()) await _details(match, visit: visit);
        return;
      }
      if (!current()) return;
      if (details.chapters.isEmpty) {
        if (!media) throw const SourceFailure(SourceIssue.noMatch);
        await _details(match, visit: visit);
        return;
      }
      await widget.onSave(visit.source, details, const []);
      if (!mounted || !current()) return;
      _saved.add(key);
      notify(context, context.l10n.addedToLibrary);
    } catch (e) {
      if (mounted && current()) notify(context, sourceMessage(context.l10n, e));
    } finally {
      if (mounted) setState(() => _saving.remove(key));
    }
  }

  Future<void> _details(BookMatch match, {CatalogVisit? visit}) async {
    if (!mounted ||
        _expired ||
        !_allowed(match.source) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final key = (match.source.id, match.book.url);
    if (visit == null && _saving.contains(key)) return;
    final fromSearch = _fromSearch;
    final review = _review;
    bool? saved;
    final scope = context.getInheritedWidgetOfExactType<DownloadScope>();
    final downloads = scope!.downloads;
    final preferences = ReadingScope.maybeOf(context);
    final openBook = scope.onOpenBook;
    if (visit == null && (preferences != null || openBook != null)) {
      try {
        final existing = await downloads.library.linkedCatalog(
          match.source.id,
          match.book.url,
        );
        if (!mounted ||
            _expired ||
            !identical(review, _review) ||
            !_allowed(match.source)) {
          return;
        }
        if (existing != null) {
          if (preferences != null) {
            await openLibraryBook(
              context,
              book: existing.book,
              library: downloads.library,
              settings: preferences,
            );
          } else {
            await openBook!(context, existing.book);
          }
          if (!mounted ||
              _expired ||
              !identical(review, _review) ||
              !_allowed(match.source)) {
            return;
          }
          final after = await downloads.library.linkedCatalog(
            match.source.id,
            match.book.url,
          );
          if (!mounted || _expired || !identical(review, _review)) return;
          setState(() {
            if (after != null) {
              _saved.add(key);
            } else {
              _saved.remove(key);
            }
          });
          return;
        }
      } catch (_) {}
    }
    if (!mounted || _expired || !identical(review, _review)) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DetailsPage(
          fromSearch: fromSearch,
          match: match,
          initialVisit: visit,
          onSave: widget.onSave,
          onMembership: (value) => saved = value,
        ),
      ),
    );
    // Reuse the identity already checked on the detail route. Scrolling
    // through a catalog must never request one lookup per book.
    if (!mounted ||
        _expired ||
        !identical(review, _review) ||
        !_allowed(match.source) ||
        saved == null ||
        (visit == null && _saving.contains(key))) {
      return;
    }
    setState(() {
      if (saved == true) {
        _saved.add(key);
      } else {
        _saved.remove(key);
      }
    });
  }

  Widget _tile(BookMatch match, ShelfLayout layout) {
    final book = match.book;
    final key = (match.source.id, book.url);
    final title = match.source.adult
        ? book.title
        : catalogSession.value?.title(book.title) ?? book.title;
    final author = [
      if (book.author.isNotEmpty) book.author,
      if (_globalSearch) match.source.name,
    ].join(' · ');
    return BookTile(
      key: ValueKey(key),
      title: title,
      author: author,
      layout: layout,
      cover: CatalogCover(
        source: match.source,
        book: book.url,
        missingLabel: layout == ShelfLayout.cover
            ? BookCaption(title: title, author: author, overlay: true)
            : null,
      ),
      trailing: _saving.contains(key)
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : _saved.contains(key)
          ? Icon(
              Icons.library_add_check_rounded,
              semanticLabel: context.l10n.inLibrary,
            )
          : null,
      onTap: () => _details(match),
      onLongPress: () => _add(match),
    );
  }
}
