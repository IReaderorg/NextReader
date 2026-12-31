part of 'source_library.dart';

/// Hold the installed source that produced this screen. A library lookup
/// neither refetches a catalog nor grants permission to fetch a chapter.
final class CatalogVisit {
  CatalogVisit._(this._service, this._entry, this._book);
  final SourceLibrary _service;
  final InstalledSource _entry;
  final RemoteBook _book;
  Source get source => _entry.source;

  // Long-press can check an existing link before any network request.
  // Keep the reviewed catalog (or failure) until the user chooses retry.
  Future<BookDetails>? _details;
  Future<BookDetails> get details => loadDetails();

  bool get supportsProgressive => _service.catalog is ProgressiveCatalog;
  bool get hasLoadedDetails => _details != null;

  BookDetails? get cachedDetails =>
      _service._cachedBookDetails(_entry, _book.url);

  void cacheDetails(BookDetails details, {bool persist = false}) {
    _details = Future<BookDetails>.value(details);
    if (persist) {
      _service._storeBookDetails(_entry, _book.url, details);
    }
  }

  Future<BookDetails?> loadPersistedDetails() async {
    final Object store = _service.catalog;
    if (store is! PersistentBookCache) return null;
    final cached = await store.loadCachedBook(source, _book);
    if (cached != null && cached.book.url == _book.url) {
      _service._storeBookDetails(_entry, _book.url, cached);
      return cached;
    }
    return null;
  }

  Future<void> persistDetails(BookDetails details) async {
    final Object store = _service.catalog;
    if (store is! PersistentBookCache) return;
    await store.storeCachedBook(source, details);
  }

  void invalidateCache() {
    _details = null;
    _service._invalidateBookDetails(_entry, _book.url);
    final Object store = _service.catalog;
    if (store is PersistentBookCache) {
      store.invalidateCachedBook(source, _book.url);
    }
  }

  Future<BookInfoResult> loadBookInfo({CatalogSelection? selection}) async {
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    final info = await _service._bookInfo(_entry, _book, selection);
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    if (info.details.book.url != _book.url) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.catalog,
      );
    }
    return info;
  }

  Future<ChapterBatch> loadChapterPage(
    String chaptersKey,
    int page, {
    CatalogSelection? selection,
  }) async {
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    final batch = await _service._chapterPage(
      _entry,
      chaptersKey,
      page,
      selection,
    );
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    return batch;
  }

  Future<BookDetails> loadDetails({CatalogSelection? selection}) =>
      _details ??= _fetch(selection);

  Future<BookDetails> _fetch(CatalogSelection? selection) async {
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    final details = await _service._details(_entry, _book, selection);
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    if (details.book.url != _book.url) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.catalog,
      );
    }
    return details;
  }

  Future<CatalogLink?> lookup({Uri? chapterUrl}) async {
    _service._recheck(_entry, source.base);
    final link = await _service.library.linkedCatalog(
      source.id,
      _book.url,
      chapterUrl: chapterUrl,
    );
    _service._recheck(_entry, link == null ? source.base : _book.url);
    return link;
  }

  /// A removed, reassigned or restored link needs a fresh action, even when
  /// its address is unchanged. Read progress can change under the same link.
  Future<CatalogLink?> confirm(CatalogLink? shown, {Uri? chapterUrl}) async {
    final current = await lookup(chapterUrl: chapterUrl);
    if (shown?.book.id != current?.book.id ||
        shown?.revision != current?.revision) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.catalog,
      );
    }
    // A cached mapping may predate another session's migration.
    if (current != null && current.ordinal != null) {
      _service.forget(current.book.id);
    }
    return current;
  }

  Future<String> preview(
    RemoteChapter chapter, {
    CatalogSelection? selection,
  }) async {
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    final text = await _service._read(_entry, chapter, selection);
    if (selection?.current() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    _service._recheck(_entry, source.base);
    return text;
  }
}

extension SourceCatalogVisit on SourceLibrary {
  Future<CatalogVisit> visitCatalog(BookMatch match) async {
    await registry.load();
    final entry = _installation(match.source, match.source.base);
    return CatalogVisit._(this, entry, match.book);
  }
}
