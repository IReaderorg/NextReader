import 'dart:typed_data';

import '../../library/domain/library.dart';
import '../../migration/domain/migration.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/domain/source.dart';
import 'downloads.dart';
import 'linked_library.dart';
import 'source_covers.dart';

part 'source_migration.dart';

/// The library stores identities, never trust grants. Every network read uses
/// the currently enabled installation and discards responses after a change.
class SourceLibrary {
  SourceLibrary(
    this.library,
    this.registry,
    this.catalog,
    QueueStore store, {
    this.covers,
  }) {
    queue = DownloadQueue(store, _fetch);
  }
  final LinkedLibrary library;
  final SourceRegistry registry;
  final Catalog catalog;
  final SourceCovers? covers;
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
    final entry = _installation(source, details.book.url);
    final book = await library.linkSource(source.id, details);
    forget(book.id);
    if (selection.isNotEmpty) {
      final stored = await _linked(book.id);
      final urls = selection.map((e) => e.url).toSet();
      await download(book, [
        for (final entry in stored.byIndex.entries)
          if (urls.contains(entry.value.url)) entry.key,
      ]);
    }
    return _cover(book, entry, details.book.url);
  }

  Future<Uint8List?> previewCover(Source source, Uri book) async {
    final renderer = library;
    if (covers == null || renderer is! CoverRenderer || _disposed) return null;
    try {
      await registry.load();
      final entry = _installation(source, book);
      bool current() =>
          !_disposed && identical(registry.find(source.id), entry);
      final bytes = await covers!.preview(
        entry,
        book,
        renderer as CoverRenderer,
        current,
      );
      return current() ? bytes : null;
    } on SourceFailure {
      return null;
    }
  }

  Future<Book> _cover(
    Book book,
    InstalledSource entry,
    Uri url, {
    bool Function()? cancelled,
  }) async {
    final cache = covers;
    if (cache == null ||
        book.hasCover ||
        _disposed ||
        cancelled?.call() == true) {
      return book;
    }
    final source = entry.source;
    final image = cache.imageFor(source, url);
    if (image == null) return book;
    try {
      final record = await _linked(book.id);
      if (record.sourceId != source.id ||
          record.details.book.url != url ||
          cancelled?.call() == true) {
        return book;
      }
      _recheck(entry, url);
      final bytes = await cache
          .fetch(source, image)
          .timeout(const Duration(seconds: 5));
      if (bytes == null || cancelled?.call() == true) return book;
      _recheck(entry, url);
      return await library.saveCover(book.id, record.revision, image, bytes);
    } catch (_) {
      // Artwork must never prevent saving or updating the text.
      return book;
    }
  }

  Future<void> download(Book book, Iterable<int> indices) async {
    final chapters = await library.contents(book.id);
    final link = await _linked(book.id);
    final missing = [
      for (final i in indices)
        if (!chapters[i].available && link.byIndex.containsKey(i)) i,
    ];
    if (missing.isNotEmpty) {
      await queue.add(book.id, book.title, missing);
    }
  }

  Future<void> _fetch(int id, int index, bool Function() active) async {
    await registry.load();
    final link = await _linked(id);
    final chapter = link.byIndex[index];
    if (chapter == null) {
      throw const SourceFailure(
        'This chapter is missing from the selected source.',
      );
    }
    if (!active()) return;
    final entry = _authorized(link.sourceId, chapter.url);
    final text = await catalog.read(entry.source, chapter);
    if (!active()) return;
    _recheck(entry, chapter.url);
    await library.storeLinked(id, link.revision, index, chapter.url, text);
  }

  Future<void> readNow(int id, int index, bool Function() active) =>
      _fetch(id, index, active);

  Future<void> evict(int id, int index) => evictMany(id, {index});

  Future<void> evictMany(int id, Set<int> indices) async {
    final link = await _linked(id);
    final urls = [
      for (final index in indices)
        if (link.byIndex[index] case final chapter?) chapter.url,
    ];
    if (urls.length != indices.length) {
      throw const SourceFailure(
        'Only chapters available at the active source can be removed.',
      );
    }
    await queue.exclude(id, indices);
    await library.evictLinked(id, link.revision, urls);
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
    final previous = (await library.contents(id)).length;
    final latest = await catalog.details(entry.source, book);
    if (cancelled?.call() == true) return 0;
    _recheck(entry, book.url);
    if (book.url != latest.book.url) {
      throw const SourceFailure('The source returned a different book.');
    }
    final saved = await library.refreshLinked(
      id,
      link.revision,
      link.sourceId,
      latest,
    );
    forget(id);
    await _cover(saved, entry, latest.book.url, cancelled: cancelled);
    return saved.count - previous;
  }

  void dispose() {
    _disposed = true;
    queue.dispose();
  }
}
