import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart' show sheet;
import '../../../design/navigation.dart';
import '../../../design/reader_tabs.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';

import '../../library/presentation/book_tile.dart';
import '../../library/presentation/book_viewport.dart';
import '../../preferences/presentation/library_display.dart';
import '../domain/browse_feed.dart';
import '../domain/source.dart';
import '../domain/use_cases.dart';
import 'browse_filters.dart';
import 'details_page.dart';
import 'catalog_cover.dart';
import 'shared.dart';
import 'source_settings_page.dart';

class BrowsePage extends StatefulWidget {
  const BrowsePage({
    super.key,
    required this.sources,
    required this.onSave,
    this.searchOnly = false,
  });
  final bool searchOnly;
  final List<Source> sources;
  final SaveSelection onSave;
  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _saving = <(String, Uri)>{};
  final _saved = <(String, Uri)>{};
  late final SourceLibrary _downloads;
  late final BrowseFeed _feed;
  late final StreamSubscription<void> _changes;
  late bool _searching;
  bool _expired = false;
  ShelfLayout? _localLayout;
  bool get _globalSearch => widget.searchOnly || widget.sources.length > 1;

  @override
  void initState() {
    super.initState();
    _downloads = DownloadScope.of(context);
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
    _load(initial: true);
  }

  bool _allowed(Source source) {
    final item = _downloads.registry.find(source.id);
    return item != null && item.enabled && identical(item.source, source);
  }

  @override
  void dispose() {
    _changes.cancel();
    _feed.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _more() {
    if (!mounted ||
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

  Future<void> _load({
    bool initial = false,
    String? query,
    SourceOrder? order,
    Map<String, String>? filters,
  }) async {
    final replacing = query != null || order != null || filters != null;
    final task = replacing
        ? _feed.restart(query: query ?? '', order: order, filters: filters)
        : _feed.load();
    if (replacing && _scroll.hasClients) _scroll.jumpTo(0);
    if (!initial) setState(() {});
    await task;
    if (!mounted || _expired) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _scroll.hasClients &&
          _scroll.position.maxScrollExtent == 0) {
        _more();
      }
    });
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

  Future<void> _add(BookMatch match) async {
    final key = (match.source.id, match.book.url);
    if (_saving.contains(key) || !_allowed(match.source) || _expired) return;
    setState(() => _saving.add(key));
    try {
      final visit = await _downloads.visitCatalog(match);
      final linked = await visit.lookup();
      if (!mounted || !_allowed(match.source) || _expired) return;
      if (linked != null) {
        _saved.add(key);
        notify(context, context.l10n.inLibrary);
        return;
      }
      _saved.remove(key);
      final details = await visit.details;
      if (!mounted || !_allowed(match.source) || _expired) return;
      if (details.chapters.isEmpty) {
        throw const SourceFailure(SourceIssue.noMatch);
      }
      await widget.onSave(visit.source, details, const []);
      _saved.add(key);
      if (mounted) notify(context, context.l10n.addedToLibrary);
    } catch (e) {
      if (mounted) notify(context, sourceMessage(context.l10n, e));
    } finally {
      if (mounted) setState(() => _saving.remove(key));
    }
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
              HomeToolbar(
                title,
                leading: const BackButton(),
                hint: strings.search,
                controller: _input,
                onClose: _searching && !_expired ? _close : null,
                onSubmit: (query) {
                  FocusScope.of(context).unfocus();
                  _load(query: query);
                },
                onClear: () {
                  _input.clear();
                  _load(query: '');
                },
                actions: _expired
                    ? const []
                    : [
                        if (_globalSearch || widget.sources.single.canSearch)
                          IconButton(
                            tooltip: strings.search,
                            icon: const Icon(Icons.search_rounded),
                            onPressed: () => setState(() => _searching = true),
                          ),
                        if (!_globalSearch)
                          IconButton(
                            tooltip: strings.sourceReportSettings,
                            icon: const Icon(Icons.public_rounded),
                            onPressed: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) => SourceSettingsPage(
                                  source: widget.sources.single,
                                ),
                              ),
                            ),
                          ),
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
                        ),
                      ],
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
                    : _content(layout, settings?.columns ?? 0),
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
      return Center(
        child: SourceMessage(
          context.l10n.catalogSearchHint,
          icon: Icons.search,
        ),
      );
    }
    final entries = _feed.matches;
    if (entries.isEmpty && _feed.loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final Widget? footer;
    if (_feed.errors.isNotEmpty) {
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
        retry: () => _load(query: _feed.query),
      );
    } else if (entries.isEmpty) {
      footer = SourceMessage(
        context.l10n.noResultsFound,
        icon: Icons.search_off_rounded,
      );
    } else if (_feed.loading) {
      footer = const LinearProgressIndicator();
    } else {
      footer = null;
    }
    return RefreshIndicator(
      onRefresh: () => _load(query: _feed.query),
      child: BookViewport(
        key: ValueKey((_feed.query, _feed.order, _feed.filters, layout)),
        controller: _scroll,
        layout: layout,
        columns: columns,
        itemCount: entries.length,
        footer: footer,
        itemBuilder: (context, i, effective) => _tile(entries[i], effective),
      ),
    );
  }

  Widget _tile(BookMatch match, ShelfLayout layout) {
    final book = match.book;
    final key = (match.source.id, book.url);
    final author = [
      if (book.author.isNotEmpty) book.author,
      if (_globalSearch) match.source.name,
    ].join(' · ');
    return BookTile(
      key: ValueKey(key),
      title: book.title,
      author: author,
      layout: layout,
      cover: CatalogCover(
        source: match.source,
        book: book.url,
        missingLabel: layout == ShelfLayout.cover
            ? BookCaption(title: book.title, author: author, overlay: true)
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
      onTap: () async {
        bool? saved;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => DetailsPage(
              match: match,
              onSave: widget.onSave,
              onMembership: (value) => saved = value,
            ),
          ),
        );
        // Reuse the identity already checked on the detail route. Scrolling
        // through a catalog must never request one lookup per book.
        if (!mounted || _expired || saved == null || _saving.contains(key)) {
          return;
        }
        setState(() {
          if (saved == true) {
            _saved.add(key);
          } else {
            _saved.remove(key);
          }
        });
      },
      onLongPress: () => _add(match),
    );
  }
}
