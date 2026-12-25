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

  @override
  Widget build(BuildContext context) {
    final options = settings.similarTitles;
    if (!options.enabled ||
        (!explore && options.exploreOnly) ||
        service.library is! SimilarTitleRepository ||
        SecurityScope.maybeOf(context)?.sealed == true) {
      return const SizedBox.shrink();
    }
    final strings = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(strings.similarTitle),
        if (options.match == SimilarMatch.category && bookId == null)
          Text(strings.similarSaveFirst)
        else if (options.match == SimilarMatch.genre &&
            (genres?.isEmpty ?? true))
          Text(strings.similarNoGenre)
        else
          _Suggestions(
            key: ValueKey((service, bookId, title, sourceId, genres, options)),
            page: this,
          ),
        if (options.match == SimilarMatch.name &&
            onSave != null &&
            !settings.incognito &&
            service.library is SimilarCatalog)
          OutlinedButton.icon(
            icon: const Icon(Icons.travel_explore_outlined),
            label: Text(strings.similarOnline),
            onPressed: !enabled
                ? null
                : () async {
                    await Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => _SimilarSourceSearch(
                          page: this,
                          catalog: service.library as SimilarCatalog,
                          options: options,
                        ),
                      ),
                    );
                  },
          ),
      ],
    );
  }
}

class _Suggestions extends StatefulWidget {
  const _Suggestions({super.key, required this.page});
  final SimilarTitles page;

  @override
  State<_Suggestions> createState() => _SuggestionsState();
}

class _SuggestionsState extends State<_Suggestions> {
  late Future<List<Book>> _results;
  late final StreamSubscription<void> _visibility;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _results = _load();
    _visibility = widget.page.service.registry.changes.listen((_) {
      if (mounted) setState(() => _results = _load());
    });
  }

  @override
  void dispose() {
    unawaited(_visibility.cancel());
    super.dispose();
  }

  Future<List<Book>> _load() async {
    final page = widget.page;
    final service = page.service;
    await service.registry.load();
    if (!mounted) return const [];
    final library = service.library;
    final ids = await (library as SimilarTitleRepository).similarTitleIds(
      bookId: page.bookId,
      title: page.title,
      sourceId: page.sourceId,
      genres: page.genres ?? const [],
      visibleSources: [
        for (final entry in service.registry.entries)
          if (entry.enabled) entry.source.id,
      ],
      options: page.settings.similarTitles,
    );
    if (!mounted || ids.isEmpty) return const [];
    return library.shelfPage(ids);
  }

  bool _visible(Book book) {
    final id = book.sourceId;
    return id == null || widget.page.service.registry.find(id)?.enabled == true;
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
      if (mounted) setState(() => _results = _load());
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
          trailing: TextButton(
            onPressed: () => setState(() => _results = _load()),
            child: Text(strings.retry),
          ),
        );
      }
      final books = snapshot.requireData
          .where(_visible)
          .toList(growable: false);
      if (books.isEmpty) return Text(strings.noMatchesFound);
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final book in books)
              SizedBox(
                width: 220,
                child: Card(
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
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
                    onTap: widget.page.enabled && !_opening
                        ? () => _open(book)
                        : null,
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}
