import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../downloads/domain/source_library.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/details_page.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_view.dart';
import '../domain/similar_titles.dart';
import 'open_library_book.dart';
import 'shelf_pages.dart';

part 'similar_source_search.dart';

/// Local byline lookup. Only an unsupported host falls back automatically
/// to the shelf's broader title/author search.
class LibraryAuthorResults extends StatefulWidget {
  const LibraryAuthorResults({
    super.key,
    required this.library,
    required this.original,
    required this.settings,
    required this.current,
  });

  final ShelfQueries library;
  final Book original;
  final ReadingPreferences settings;
  final bool Function() current;

  @override
  State<LibraryAuthorResults> createState() => _LibraryAuthorResultsState();
}

class _LibraryAuthorResultsState extends State<LibraryAuthorResults> {
  ShelfPages? _pages;
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _hasExact = false;
  late bool _broad = widget.library is! ShelfAuthorQueries;
  int _self = -1;
  bool _failed = false;
  int _request = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_request == 0) unawaited(_search());
  }

  @override
  void dispose() {
    _scroll.dispose();
    _pages?.dispose();
    super.dispose();
  }

  Future<void> _search({bool? broad}) async {
    if (!mounted || !widget.current()) return;
    final route = ModalRoute.of(context);
    if (route?.isCurrent != true) return;
    if (broad == null
        ? _request > 0 && !_failed
        : !_hasExact || broad == _broad) {
      return;
    }
    final author = widget.original.author.trim();
    if (author.isEmpty) return;
    final library = widget.library;
    final request = ++_request;
    bool current() =>
        mounted &&
        request == _request &&
        route?.isActive == true &&
        widget.current();
    if (request > 1) {
      _pages?.dispose();
      setState(() {
        _pages = null;
        _self = -1;
        _failed = false;
        _broad = broad ?? _broad;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    void failed(Object _) {
      if (!current()) return;
      _pages?.dispose();
      setState(() {
        _pages = null;
        _failed = true;
      });
    }

    try {
      ShelfSnapshot? exact;
      if (!_broad) {
        exact = await (library as ShelfAuthorQueries).booksByAuthor(
          widget.original,
          limit: ShelfPages.size,
        );
        if (!current()) return;
        if (exact == null) {
          setState(() {
            _hasExact = false;
            _broad = true;
          });
        } else {
          _hasExact = true;
        }
      }
      final result =
          exact ??
          await library.queryShelf(
            widget.original.archived ? ShelfView().archive : ShelfView(),
            search: author,
            limit: ShelfPages.size,
          );
      if (!current()) return;
      // ShelfPages validates subsequent windows against these same IDs.
      if (result.items.length > result.ids.length) throw const StaleShelf();
      for (var i = 0; i < result.items.length; i++) {
        if (result.items[i].id != result.ids[i]) throw const StaleShelf();
      }
      // Exact snapshots already exclude this ID. Broad snapshots must
      // retain their original page boundaries when skipping it.
      _self = _broad ? result.ids.indexOf(widget.original.id) : -1;
      setState(
        () => _pages = ShelfPages(
          result,
          load: (ids) async {
            if (!current()) throw const StaleShelf();
            return library.shelfPage(ids);
          },
          failed: failed,
        ),
      );
    } catch (error) {
      failed(error);
    }
  }

  Widget _item(ShelfPages pages, int index) {
    final id = pages.snapshot.ids[index];
    Widget tile(Book book) => ListTile(
      title: MetadataLabel(
        context.l10n.bookFlowLibraryBook(id, book.title),
        maxLines: 2,
      ),
      subtitle: book.author.trim().isEmpty
          ? null
          : MetadataLabel(book.author, maxLines: 2),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () {
        if (mounted &&
            widget.current() &&
            identical(_pages, pages) &&
            book.id == id &&
            ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, id);
        }
      },
    );
    final book = pages.at(index);
    if (book != null) return tile(book);
    return ValueListenableBuilder<List<Book>?>(
      key: ValueKey(id),
      valueListenable: pages.pendingPage(index),
      builder: (_, ready, _) => ready == null
          ? const SizedBox(height: 72)
          : tile(ready[index % ShelfPages.size]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final security = SecurityScope.maybeOf(context);
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) {
        final s = context.l10n;
        if (security?.sealed == true || !widget.current()) {
          return TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.close),
          );
        }
        final pages = _pages;
        final request = _request;
        final self = _self;
        final count = pages == null
            ? 0
            : pages.snapshot.ids.length - (_self < 0 ? 0 : 1);
        return ListView.builder(
          controller: _scroll,
          padding: Space.sheet,
          shrinkWrap: count < 10,
          itemCount: count + 1,
          itemBuilder: (context, i) {
            if (i > 0) {
              final index = i - 1;
              return _item(
                pages!,
                self >= 0 && index >= self ? index + 1 : index,
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.original.archived
                            ? s.organizeArchive
                            : s.shelfSearch,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: s.copy,
                      onPressed: () {
                        if (widget.current()) {
                          copyText(context, widget.original.author);
                        }
                      },
                      icon: const Icon(Icons.copy_outlined),
                    ),
                    const CloseButton(),
                  ],
                ),
                SelectableText(
                  widget.original.author,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: Space.sm),
                if (_hasExact)
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.bookFlowAuthorBroaden),
                    subtitle: Text(
                      _broad ? s.bookFlowAuthorMatches : s.bookFlowExactAuthor,
                    ),
                    value: _broad,
                    onChanged: (value) {
                      if (request == _request) unawaited(_search(broad: value));
                    },
                  )
                else
                  Text(
                    _broad ? s.bookFlowAuthorMatches : s.bookFlowExactAuthor,
                  ),
                const SizedBox(height: Space.md),
                if (_failed)
                  ListTile(
                    title: Text(s.shelfLoadFailed),
                    trailing: TextButton(
                      onPressed: () {
                        if (request == _request) unawaited(_search());
                      },
                      child: Text(s.retry),
                    ),
                  )
                else if (pages == null)
                  const LoadingBar()
                else
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      count == 0
                          ? s.noMatchesFound
                          : s.settingsResultCount(count),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

/// Shelf suggestions stay local. Source search requires a separate review.
class SimilarTitles extends StatelessWidget {
  const SimilarTitles({
    super.key,
    required this.service,
    required this.settings,
    required this.bookId,
    required this.title,
    required this.sourceId,
    required this.genres,
    required this.explore,
    required this.onReturn,
    this.originalUrl,
    this.onSave,
    this.enabled = true,
  });

  final SourceLibrary service;
  final ReadingPreferences settings;
  final int? bookId;
  final String title;
  final String? sourceId;
  final String? originalUrl;
  final SaveSelection? onSave;
  final List<String>? genres;
  final bool explore;
  final bool enabled;
  final VoidCallback onReturn;

  bool get _canSearch =>
      settings.similarTitles.enabled &&
      settings.similarTitles.match == SimilarMatch.name &&
      onSave != null &&
      !settings.incognito &&
      service.library is SimilarCatalog;

  Future<void> _review(BuildContext context, [Book? suggestion]) async {
    if (!enabled ||
        !_canSearch ||
        SecurityScope.maybeOf(context)?.sealed == true ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final options = settings.similarTitles;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _SimilarSourceSearch(
          page: this,
          suggestion: suggestion,
          catalog: service.library as SimilarCatalog,
          options: options,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final options = settings.similarTitles;
    final security = SecurityScope.maybeOf(context);
    if (!options.enabled ||
        (!explore && options.exploreOnly) ||
        service.library is! SimilarTitleRepository ||
        security?.sealed == true) {
      return const SizedBox.shrink();
    }
    final strings = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          !explore &&
                  originalUrl == null &&
                  options.match == SimilarMatch.genre &&
                  genres?.isNotEmpty == true
              ? strings.bookFlowLibraryGenres
              : strings.similarTitle,
        ),
        if (options.match == SimilarMatch.category && bookId == null)
          Text(strings.similarSaveFirst)
        else if (options.match == SimilarMatch.genre &&
            (genres?.isEmpty ?? true))
          Text(strings.similarNoGenre)
        else
          _Suggestions(
            key: ValueKey((
              service,
              bookId,
              title,
              sourceId,
              genres,
              options,
              security?.coverSession,
              security?.session.adultLocked,
            )),
            page: this,
            options: options,
          ),
        if (_canSearch)
          OutlinedButton.icon(
            icon: const Icon(Icons.travel_explore_outlined),
            label: Text(strings.similarOnline),
            onPressed: enabled ? () => _review(context) : null,
          ),
      ],
    );
  }
}

class _Suggestions extends StatefulWidget {
  const _Suggestions({super.key, required this.page, required this.options});
  final SimilarTitles page;
  final SimilarOptions options;

  @override
  State<_Suggestions> createState() => _SuggestionsState();
}

class _SuggestionsState extends State<_Suggestions> {
  late Future<List<Book>> _results;
  late final StreamSubscription<void> _visibility;
  bool _opening = false;
  int _revision = 0;
  SecurityController? _security;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _security = SecurityScope.maybeOf(context);
  }

  @override
  void initState() {
    super.initState();
    _results = _load();
    _visibility = widget.page.service.registry.changes.listen((_) => _reload());
  }

  @override
  void dispose() {
    unawaited(_visibility.cancel());
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    final next = _load();
    setState(() {
      _results = next;
    });
  }

  Future<List<Book>> _load() async {
    final request = ++_revision;
    final page = widget.page;
    final service = page.service;
    final options = widget.options;
    bool current() =>
        mounted &&
        request == _revision &&
        _security?.sealed != true &&
        options.enabled &&
        (page.explore || !options.exploreOnly) &&
        identical(options, page.settings.similarTitles);
    if (!current()) return const [];
    await service.registry.load();
    if (!current()) return const [];
    final library = service.library;
    final ids = await (library as SimilarTitleRepository).similarTitleIds(
      bookId: page.bookId,
      title: page.title,
      sourceId: page.sourceId,
      genres: page.genres ?? const [],
      visibleSources: [
        for (final entry in service.registry.entries)
          if (entry.enabled &&
              (!entry.source.adult || _security?.session.adultLocked != true))
            entry.source.id,
      ],
      options: options,
    );
    if (!current() || ids.isEmpty) return const [];
    final books = await library.shelfPage(ids);
    if (!current()) return const [];
    final requested = ids.toSet()..remove(page.bookId);
    return [
      for (final book in books)
        if (requested.remove(book.id)) book,
    ];
  }

  bool _visible(Book book) {
    final id = book.sourceId;
    if (_security?.sealed == true) return false;
    if (id == null) return true;
    final source = widget.page.service.registry.find(id);
    return source != null &&
        source.enabled &&
        (!source.source.adult || _security?.session.adultLocked != true);
  }

  Future<void> _open(Book book) async {
    if (_opening || !widget.page.enabled || !_visible(book)) return;
    final page = widget.page;
    setState(() => _opening = true);
    try {
      await openLibraryBook(
        context,
        book: book,
        library: page.service.library,
        settings: page.settings,
      );
      if (!mounted) return;
      widget.page.onReturn();
      _reload();
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Book>>(
    future: _results,
    builder: (context, snapshot) {
      final strings = context.l10n;
      if (snapshot.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator();
      }
      if (snapshot.hasError) {
        return ListTile(
          title: Text(strings.shelfLoadFailed),
          trailing: TextButton(onPressed: _reload, child: Text(strings.retry)),
        );
      }
      final books = snapshot.requireData
          .where(_visible)
          .toList(growable: false);
      if (books.isEmpty) return Text(strings.noMatchesFound);
      final revision = _revision;
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final book in books)
              SizedBox(
                key: ValueKey(book.id),
                width: 220,
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        contentPadding: const EdgeInsets.all(Space.sm),
                        title: Text(
                          book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            if (book.author.isNotEmpty) book.author,
                            if (book.sourceId case final id?)
                              widget.page.service.registry
                                      .find(id)
                                      ?.source
                                      .name ??
                                  strings.bookLocal
                            else
                              strings.bookLocal,
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Icon(
                          Icons.library_books_outlined,
                          semanticLabel: strings.inLibrary,
                        ),
                        onTap: widget.page.enabled && !_opening
                            ? () {
                                if (revision == _revision) {
                                  unawaited(_open(book));
                                }
                              }
                            : null,
                      ),
                      if (widget.page._canSearch)
                        TextButton.icon(
                          icon: const Icon(Icons.travel_explore_outlined),
                          label: Text(strings.similarOnline),
                          onPressed: !widget.page.enabled || _opening
                              ? null
                              : () {
                                  if (revision == _revision && _visible(book)) {
                                    unawaited(
                                      widget.page._review(context, book),
                                    );
                                  }
                                },
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}
