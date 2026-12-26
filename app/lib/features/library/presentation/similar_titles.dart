import 'dart:async';

import 'package:material_ui/material_ui.dart';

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
import '../domain/similar_titles.dart';
import 'open_library_book.dart';

part 'similar_source_search.dart';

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
    if (!enabled || !_canSearch || SecurityScope.maybeOf(context)?.sealed == true ||
        ModalRoute.of(context)?.isCurrent != true) return;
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
          !explore && originalUrl == null && options.match == SimilarMatch.genre &&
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
            key: ValueKey((service, bookId, title, sourceId, genres, options,
                security?.coverSession, security?.session.adultLocked)),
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
    bool current() => mounted && request == _revision && _security?.sealed != true &&
        options.enabled && (page.explore || !options.exploreOnly) &&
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
    return [for (final book in books) if (requested.remove(book.id)) book];
  }

  bool _visible(Book book) {
    final id = book.sourceId;
    if (_security?.sealed == true) return false;
    if (id == null) return true;
    final source = widget.page.service.registry.find(id);
    return source != null && source.enabled &&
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
                          widget.page.service.registry.find(id)?.source.name ??
                              strings.bookLocal
                        else
                          strings.bookLocal,
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Icon(Icons.library_books_outlined,
                        semanticLabel: strings.inLibrary),
                    onTap: widget.page.enabled && !_opening
                        ? () {
                            if (revision == _revision) unawaited(_open(book));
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
                                unawaited(widget.page._review(context, book));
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
