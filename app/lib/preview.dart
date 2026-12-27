import 'dart:typed_data';

import 'features/downloads/domain/downloads.dart';
import 'features/downloads/domain/linked_library.dart';
import 'features/downloads/domain/storage_cleanup.dart';
import 'features/sources/domain/source.dart';
import 'features/library/domain/chapter_health.dart';
import 'features/library/domain/library.dart';
import 'features/library/domain/library_diagnostics.dart';
import 'features/library/domain/notebook.dart';

import 'features/library/domain/shelf/shelf_mutations.dart';
import 'features/library/domain/shelf/shelf_queries.dart';
import 'features/library/domain/shelf/shelf_view.dart';

part 'preview_notebook.dart';
part 'preview_shelf.dart';
part 'preview_shelf_queries.dart';
part 'preview_storage.dart';

LinkedLibrary createLibrary() => PreviewLibrary();

/// Only reachable through the browser preview and tests.
class PreviewLibrary
    with _PreviewNotebook, _PreviewShelf, _PreviewShelfQueries, _PreviewStorage
    implements LinkedLibrary, LibraryDiagnosticsReader {
  PreviewLibrary({bool empty = false}) {
    if (!empty) {
      _add(
        'An Atlas of Rain',
        'Ellis Park',
        'At the weather station, the maps were stored in a chest of shallow drawers.',
      );
      _add(
        'Wild Orchard',
        'Inez Rowe',
        'On the first warm day in March we carried the kitchen table into the orchard.',
      );
      _sample();
    }
  }

  /// Metadata-only shelves for paging and selection tests. Normal imports
  /// still use the regular fixture constructor with actual chapter contents.
  PreviewLibrary.fromBooks(Iterable<Book> books) {
    for (final book in books) {
      _shelf[book.id] = book;
      if (book.id > _next) _next = book.id;
    }
  }

  @override
  final _links = <int, LinkedBook>{};

  @override
  Future<List<int>> linkedIds() async => _links.keys.toList();

  @override
  Future<List<RefreshTarget>> refreshTargets(List<int> bookIds) async => [
    for (final id in bookIds)
      if (_links[id] case final link?)
        (
          bookId: id,
          revision: link.revision,
          sourceId: link.sourceId,
          book: link.details.book,
        ),
  ];

  @override
  Future<LinkedBook?> linkedBook(int id) async => _links[id];

  MapEntry<int, LinkedBook>? _catalogEntry(String sourceId, Uri bookUrl) =>
      _links.entries
          .where(
            (e) =>
                e.value.sourceId == sourceId &&
                e.value.details.book.url == bookUrl,
          )
          .firstOrNull;

  @override
  Future<CatalogLink?> linkedCatalog(
    String sourceId,
    Uri bookUrl, {
    Uri? chapterUrl,
  }) async {
    final entry = _catalogEntry(sourceId, bookUrl);
    if (entry == null) return null;
    final book = _shelf[entry.key]!;
    return (
      book: book,
      read: book.count - (book.unread ?? book.count),
      revision: entry.value.revision,
      ordinal: chapterUrl == null
          ? null
          : entry.value.byIndex.entries
                .where((e) => e.value.url == chapterUrl)
                .firstOrNull
                ?.key,
    );
  }

  @override
  Future<Book?> addSource(String sourceId, BookDetails details) async {
    if (_catalogEntry(sourceId, details.book.url) != null) return null;
    return linkSource(sourceId, details);
  }

  @override
  Future<Book> linkSource(String sourceId, BookDetails details) async {
    final existing = _catalogEntry(sourceId, details.book.url);
    final id =
        existing?.key ??
        _insert(details.book.title, details.book.author, []).id;
    final chapters = <Uri, RemoteChapter>{
      for (final c
          in existing?.value.details.chapters ?? const <RemoteChapter>[])
        c.url: c,
      for (final c in details.chapters) c.url: c,
    }.values.toList();
    _links[id] = LinkedBook(
      sourceId: sourceId,
      details: (
        book: details.book,
        summary: details.summary,
        genres: details.genres ?? existing?.value.details.genres,
        publicationStatus:
            details.publicationStatus ??
            existing?.value.details.publicationStatus,
        chapters: chapters,
      ),
    );
    _text[id] = [
      for (final (index, chapter) in chapters.indexed)
        (
          title: chapter.title,
          text: index < _text[id]!.length ? _text[id]![index].text : '',
        ),
    ];
    _update(id);
    return _shelf[id]!;
  }

  Future<void> _setChapter(int id, Uri url, String text) async {
    final index = _links[id]!.byIndex.entries
        .firstWhere((entry) => entry.value.url == url)
        .key;
    _text[id]![index] = (title: _text[id]![index].title, text: text);
    _update(id);
  }

  @override
  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  ) async {
    final state = _links[id]!;
    if (state.revision != revision || state.byIndex[index]?.url != url) {
      throw StateError('Stale download.');
    }
    await _setChapter(id, url, text);
  }

  @override
  Future<RefreshResult> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  ) async {
    final state = _links[id]!;
    if (state.sourceId != sourceId ||
        state.revision != revision ||
        state.details.book.url != details.book.url) {
      throw StateError('Stale link.');
    }
    final previous = _shelf[id]!.count;
    final book = await linkSource(sourceId, details);
    return (book: book, added: book.count - previous);
  }

  @override
  Future<Book> saveCover(int id, int revision, Uri url, Uint8List bytes) async {
    if (_links[id]!.revision != revision) throw StateError('Stale cover.');
    _covers[id] = bytes;
    _update(id);
    return _shelf[id]!;
  }

  final _covers = <int, Uint8List>{};

  @override
  Future<int> changeChapters(
    int bookId,
    List<int> indices, {
    bool? read,
    bool? bookmarked,
  }) async {
    final selected = indices.toSet();
    if (selected.any((i) => i < 0 || i >= _text[bookId]!.length)) {
      throw StateError('No such chapter.');
    }
    for (final index in selected) {
      if (read != null) await markRead(bookId, index, read);
      if (bookmarked != null) await bookmark(bookId, index, bookmarked);
    }
    return selected.length;
  }

  @override
  Future<int> evictLinked(int id, int revision, List<Uri> urls) async {
    if (_links[id]!.revision != revision) throw StateError('Stale link.');
    for (final url in urls.toSet()) {
      await _setChapter(id, url, '');
    }
    return urls.toSet().length;
  }

  @override
  final _shelf = <int, Book>{};
  @override
  final _text = <int, List<Chapter>>{};
  final _added = <int, double>{};
  final _history = <(int, int), double>{};
  final _marks = <(int, int)>{};
  int _next = 0;

  Book _sample() => _add(
    'The Night Ferry',
    'Nora Vale',
    'The last ferry left the island at eleven. At eleven fifteen, with the pier lights already out, Mara heard a bicycle bell halfway across the water.\n\nShe set her mug on the ticket counter. A single lamp was coming towards her, bobbing with the slow, uneven rhythm of somebody pedalling uphill.',
  );

  Book _add(String title, String author, String text) => _insert(
    title,
    author,
    [
      (title: 'Chapter 1', text: text),
      (title: 'Chapter 2', text: 'By morning the air was as still as the sea.'),
    ],
  );

  int _availableCount(int id) =>
      _text[id]!.where((e) => e.text.isNotEmpty).length;

  Book _insert(String title, String author, List<Chapter> chapters) {
    final id = ++_next;
    _text[id] = chapters;
    _added[id] = DateTime.now().millisecondsSinceEpoch / 1000;
    return _shelf[id] = Book(
      id: id,
      title: title,
      author: author,
      count: chapters.length,
      downloaded: _availableCount(id),
      isLocal: true,
      fetchedAt: _added[id]!,
    );
  }

  @override
  Future<List<Book>> books() async => _shelf.values.toList();

  @override
  Future<LibraryDiagnostics> libraryDiagnostics({
    required bool checkIntegrity,
  }) async {
    // The preview has no on-disk database to inspect.
    final chapters = _shelf.values.fold(0, (n, b) => n + b.count);
    return LibraryDiagnostics(
      LibraryHealth.preview,
      counts: (
        books: _shelf.length,
        linkedBooks: _links.length,
        chapters: chapters,
        downloadedChapters: _shelf.values.fold(
          0,
          (n, b) => n + (b.downloaded ?? b.count),
        ),
        unreadChapters: _shelf.values.fold(
          0,
          (n, b) => n + (b.unread ?? (b.finished ? 0 : b.count - b.chapter)),
        ),
        categories: _collections.length,
        queuedDownloads: 0,
      ),
    );
  }

  @override
  Future<Book> importBook() async => _sample();
  @override
  Future<Book> saveBook(
    String title,
    String author,
    List<Chapter> chapters,
  ) async => _insert(title, author, chapters);
  @override
  Future<Uint8List?> cover(int id) async => _covers[id];
  @override
  Future<List<ChapterInfo>> contents(int id) async => [
    for (final (i, ch) in _text[id]!.indexed)
      (
        title: ch.title,
        bookmarked: _marks.contains((id, i)),
        available: ch.text.isNotEmpty,
        wasRead: _read.contains((id, i)),
        addedAt: 0.0,
        uploadedAtMs: null,
      ),
  ];
  @override
  Future<Chapter> read(int id, int chapter) async => _text[id]![chapter];

  @override
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    // Preview chapters are fixtures. Only the engine inspects actual content.
    final rows = await contents(id);
    final available = rows.where((row) => row.available).length;
    if (cancelled?.call() != true) onProgress?.call(available, available);
    return ChapterHealthReport(
      totalChapters: rows.length,
      scannedChapters: available,
      missingOffline: rows.length - available,
      issues: const [],
    );
  }

  @override
  void _update(int id, {int? chapter, double? progress, bool? favorite}) {
    final b = _shelf[id]!;
    final count = _text[id]!.length;
    _shelf[id] = Book(
      id: id,
      title: b.title,
      author: b.author,
      count: count,
      hasCover: _covers.containsKey(id),
      isLocal: !_links.containsKey(id),
      sourceId: _links[id]?.sourceId,
      sourceLanguage: b.sourceLanguage,
      fetchedAt: b.fetchedAt,
      publicationStatus:
          _links[id]?.details.publicationStatus ?? b.publicationStatus,
      lastUpdated: b.lastUpdated,
      unread: count - _read.where((e) => e.$1 == id).length,
      downloaded: _availableCount(id),
      chapter: chapter ?? b.chapter,
      progress: progress ?? b.progress,
      lastRead: chapter == null
          ? b.lastRead
          : DateTime.now().millisecondsSinceEpoch / 1000,
      favorite: favorite ?? b.favorite,
    );
  }

  @override
  Future<void> position(int id, int chapter, double progress) async {
    if (progress >= 1) _readFlag((id, chapter), true);
    _history[(id, chapter)] = DateTime.now().millisecondsSinceEpoch / 1000;
    _update(id, chapter: chapter, progress: progress);
  }

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    final needle = filter.search?.trim().toLowerCase();
    final hasNeedle = needle != null && needle.isNotEmpty;
    bool matchesBook(int bookId) => switch (filter.kind) {
      ActivityFilterKind.all => true,
      ActivityFilterKind.uncategorized => _members.values.every(
        (set) => !set.contains(bookId),
      ),
      ActivityFilterKind.category =>
        _members[filter.categoryId]?.contains(bookId) == true,
    };
    final events =
        <ChapterActivity>[
          for (final item in _text.entries)
            if (matchesBook(item.key) &&
                (history || _added[item.key]! > _updatesAfter))
              for (final (i, ch) in item.value.indexed)
                if (!history || _history.containsKey((item.key, i)))
                  (
                    bookId: item.key,
                    index: i,
                    title: ch.title,
                    time: history
                        ? _history[(item.key, i)]!
                        : _added[item.key]!,
                    available: ch.text.isNotEmpty,
                    wasRead: _read.contains((item.key, i)),
                  ),
        ]..sort((a, b) {
          final byTime = b.time.compareTo(a.time);
          if (byTime != 0) return byTime;
          final byBook = b.bookId.compareTo(a.bookId);
          if (byBook != 0) return byBook;
          return b.index.compareTo(a.index);
        });
    final filtered = <ChapterActivity>[];
    final seenBooks = <int>{};
    for (final event in events) {
      if (filter.since != null && event.time < filter.since!) continue;
      if (filter.until != null && event.time >= filter.until!) continue;
      if (hasNeedle) {
        final bookTitle = (_shelf[event.bookId]?.title ?? '').toLowerCase();
        if (!bookTitle.contains(needle) &&
            !event.title.toLowerCase().contains(needle)) {
          continue;
        }
      }
      if (history && filter.groupByNovel && !seenBooks.add(event.bookId)) {
        continue;
      }
      filtered.add(event);
    }
    return filtered.skip(offset).take(limit).toList();
  }

  double _updatesAfter = 0;

  @override
  Future<void> clearHistory({int? id}) async =>
      _history.removeWhere((pair, _) => id == null || pair.$1 == id);
  @override
  Future<void> removeHistoryEntry(int id, int index) async =>
      _history.remove((id, index));
  @override
  Future<void> clearUpdates() async {
    var cutoff = DateTime.now().millisecondsSinceEpoch / 1000;
    for (final added in _added.values) {
      if (added > cutoff) cutoff = added;
    }
    _updatesAfter = cutoff;
  }

  @override
  Future<void> markRead(int id, int index, bool value) async {
    _readFlag((id, index), value);
    _update(id);
  }

  @override
  Future<void> bookmark(int id, int chapter, bool value) async {
    if (value) {
      _marks.add((id, chapter));
    } else {
      _marks.remove((id, chapter));
    }
  }

  @override
  Future<void> favorite(int id, bool value) async =>
      _update(id, favorite: value);
  @override
  Future<Future<void> Function()> reviewRemoval(int id) async =>
      () => remove(id);

  @override
  Future<void> remove(int id) async {
    _notes.removeWhere((_, note) => note.bookId == id);
    _covers.remove(id);
    _links.remove(id);
    if (_delta.any((key) => key.$1 == id)) _delta = {};
    _shelf.remove(id);
    _text.remove(id);
    _added.remove(id);
    _read.removeWhere((e) => e.$1 == id);
    await clearHistory(id: id);
    for (final items in _members.values) {
      items.remove(id);
    }
    _marks.removeWhere((key) => key.$1 == id);
  }

  @override
  Future<bool> export(
    Book book, {
    EpubExportOptions options = const EpubExportOptions(),
  }) async => throw UnsupportedError('Export requires the native app.');
  int _last = 0;
  @override
  Future<List<Collection>> collections() async => _collections.values.toList();
  @override
  Future<Set<int>> members(int category) async => _members[category] ?? {};
  @override
  Future<int> createCollection(String name, {int? bookId}) async {
    _filingVersion++;
    final id = ++_last;
    _collections[id] = Collection(id, name);
    if (bookId != null) await assign(id, bookId, true);
    return id;
  }

  @override
  Future<void> assign(int category, int id, bool value) async {
    _filingVersion++;
    final set = _members.putIfAbsent(category, () => {});
    if (value) {
      set.add(id);
    } else {
      set.remove(id);
    }
  }

  @override
  Future<void> deleteCollection(int category) async {
    _filingVersion++;
    _collections.remove(category);
    _members.remove(category);
  }

  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async => throw UnsupportedError('Requires the native application.');
  @override
  Future<Set<int>> bookCollections(int id) async => {
    for (final c in _members.entries)
      if (c.value.contains(id)) c.key,
  };
  @override
  Future<bool> backup({bool Function()? stillApproved}) async =>
      throw UnsupportedError('Requires the native application.');
}
