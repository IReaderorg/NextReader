import '../../library/domain/library.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import 'downloads.dart';
import 'linked_library.dart';

/// The library stores identities, never trust grants. Every network read uses
/// the currently enabled installation and discards responses after a change.
class SourceLibrary {
  SourceLibrary(this.library, this.registry, this.catalog, QueueStore store) {
    queue = DownloadQueue(store, _fetch);
  }
  final LinkedLibrary library;
  final SourceRegistry registry;
  final Catalog catalog;
  late final DownloadQueue queue;

  // A sequential queue can reuse a single validated table of contents. It
  // never holds chapter text or an unbounded cache of every saved book.
  int? _cachedId;
  LinkedBook? _cached;
  bool _disposed = false;

  InstalledSource _authorized(String id, Uri url) {
    final entry = registry.find(id);
    if (_disposed || entry == null || !entry.enabled) {
      throw const SourceFailure('Install or enable this source in Extensions.');
    }
    if (url.origin != entry.source.base.origin) {
      throw const SourceFailure(
        'This book belongs to a different source website.',
      );
    }
    return entry;
  }

  void _recheck(InstalledSource entry, Uri url) {
    if (!identical(entry, _authorized(entry.source.id, url))) {
      throw const SourceFailure('Source changed. Try again.');
    }
  }

  Future<LinkedBook> _linked(int id) async {
    if (_cachedId == id && _cached != null) return _cached!;
    final record = await library.linkedBook(id);
    if (record == null) {
      throw const SourceFailure('The book no longer has a source.');
    }
    _cached = record;
    _cachedId = id;
    return record;
  }

  void forget(int id) {
    if (_cachedId == id) {
      _cachedId = null;
      _cached = null;
    }
  }

  Future<Book> save(
    Source source,
    BookDetails details,
    List<RemoteChapter> selection,
  ) async {
    await registry.load();
    final entry = _authorized(source.id, details.book.url);
    if (!identical(source, entry.source)) {
      throw const SourceFailure('Reopen this book in the updated source.');
    }
    final book = await library.linkSource(source.id, details);
    forget(book.id);
    if (selection.isNotEmpty) {
      final stored = await _linked(book.id);
      final urls = selection.map((e) => e.url).toSet();
      await download(book, [
        for (final (index, chapter) in stored.details.chapters.indexed)
          if (urls.contains(chapter.url)) index,
      ]);
    }
    return book;
  }

  Future<void> download(Book book, Iterable<int> indices) async {
    final chapters = await library.contents(book.id);
    final missing = [
      for (final i in indices)
        if (!chapters[i].available) i,
    ];
    if (missing.isNotEmpty) {
      await queue.add(book.id, book.title, missing);
    }
  }

  Future<void> _fetch(int id, int index, bool Function() active) async {
    await registry.load();
    final link = await _linked(id);
    final chapter = link.details.chapters[index];
    if (!active()) return;
    final entry = _authorized(link.sourceId, chapter.url);
    final text = await catalog.read(entry.source, chapter);
    if (!active()) return;
    _recheck(entry, chapter.url);
    await library.storeDownload(id, chapter.url, text);
  }

  Future<void> readNow(int id, int index, bool Function() active) =>
      _fetch(id, index, active);

  Future<void> evict(int id, int index) async {
    await queue.exclude(id, {index});
    final link = await _linked(id);
    await library.evictDownload(id, link.details.chapters[index].url);
  }

  Future<({int added, int failed, int checked})> refreshAll({
    bool Function()? cancelled,
    void Function(int current, int total)? progress,
  }) async {
    final books = await library.linkedIds();
    int added = 0, failed = 0, checked = 0;
    for (final id in books) {
      if (_disposed || cancelled?.call() == true) break;
      try {
        added += await refresh(id, cancelled: cancelled);
      } catch (_) {
        failed++;
      }
      progress?.call(++checked, books.length);
    }
    return (added: added, failed: failed, checked: checked);
  }

  Future<int> refresh(int id, {bool Function()? cancelled}) async {
    await registry.load();
    final link = await _linked(id);
    final book = link.details.book;
    final entry = _authorized(link.sourceId, book.url);
    final latest = await catalog.details(entry.source, book);
    if (cancelled?.call() == true) return 0;
    _recheck(entry, book.url);
    if (book.url != latest.book.url) {
      throw const SourceFailure('The source returned a different book.');
    }
    final saved = await library.linkSource(link.sourceId, latest);
    forget(id);
    return saved.count - link.details.chapters.length;
  }

  void dispose() {
    _disposed = true;
    queue.dispose();
  }
}
