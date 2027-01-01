import 'dart:async';
import 'dart:typed_data';

import '../../library/domain/library.dart';
import '../../migration/domain/migration.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/source_comparison.dart';
import '../../sources/domain/wasm_backend.dart' show WasmSourceBackend;
import 'downloads.dart';
import 'linked_library.dart';
import 'source_covers.dart';

part 'catalog_visit.dart';
part 'source_migration.dart';

typedef BookChapterStreamState = ({
  int bookId,
  int chapterCount,
  bool streaming,
});

/// One foreground refresh and any explicitly selected retries. Keep only a
/// bounded review window. A retry never broadens to a provider the user
/// has since switched to or to other books in the same category.
final class RefreshReview {
  static const _limit = 128;
  final _rows = <int, ({RefreshTarget target, RefreshProblem problem})>{};
  int _overflow = 0;

  int get total => _overflow + _rows.length;
  List<RefreshProblem> get problems =>
      List.unmodifiable(_rows.values.map((row) => row.problem));

  bool contains(RefreshProblem problem) =>
      _rows[problem.bookId]?.problem == problem;

  Map<int, RefreshTarget>? _select(List<RefreshProblem> selection) {
    if (selection.isEmpty || selection.length > _limit) return null;
    final result = <int, RefreshTarget>{};
    for (final problem in selection) {
      final row = _rows[problem.bookId];
      if (row == null || row.problem != problem || !row.problem.canRetry) {
        return null;
      }
      result[problem.bookId] = row.target;
    }
    return result;
  }

  void _failure(RefreshTarget target, Object error) {
    if (_rows.length >= _limit && !_rows.containsKey(target.bookId)) {
      _overflow++;
      return;
    }
    final issue = SourceFailure.reason(error);
    // Authentication, site challenges and persistent restrictions require a
    // separate user action. Only retry temporary failures as a group.
    final canRetry = switch (issue) {
      SourceIssue.network || SourceIssue.timeout || SourceIssue.busy => true,
      _ => false,
    };
    _rows[target.bookId] = (
      target: target,
      problem: (
        bookId: target.bookId,
        title: target.book.title,
        issue: issue,
        canRetry: canRetry,
      ),
    );
  }
}

enum ReaderDownload { downloaded, pending, queued }

/// The library stores identities, never trust grants. Every network read uses
/// the currently enabled installation and discards responses after a change.
class SourceLibrary {
  SourceLibrary(
    this.library,
    this.registry,
    this.catalog,
    DownloadStore store, {
    this.covers,
    this.downloadNewChapters,
    this.comparison,
  }) : queue = DownloadQueue(store),
       _renderer = store is CoverRenderer ? store as CoverRenderer : null;
  final LinkedLibrary library;
  final bool Function()? downloadNewChapters;
  final SourceRegistry registry;
  final Catalog catalog;
  final SourceCovers? covers;
  final CoverRenderer? _renderer;
  final SourceComparator? comparison;
  final DownloadQueue queue;

  // Only catalog operations cache the complete mapping. Interactive reads
  // and preloading use a fresh, revision-bound selection.
  int _libraryGeneration = 0;
  int? _cachedId;
  LinkedBook? _cached;
  bool _disposed = false;
  static const _missingSource = SourceFailure(SourceIssue.noLink);
  static const _maxCachedBooks = 64;
  static const _requestDelaySettingKey = '__omnira_request_delay_ms';
  final _bookDetailsCache = <(InstalledSource, Uri), BookDetails>{};
  final _chapterStreamController =
      StreamController<BookChapterStreamState>.broadcast();
  final _chapterStreams = <int, BookChapterStreamState>{};
  final _chapterSyncChains = <int, Future<void>>{};
  final _activeLibraryStreams = <int>{};

  Stream<BookChapterStreamState> get chapterStreamUpdates =>
      _chapterStreamController.stream;

  BookChapterStreamState? chapterStreamFor(int bookId) =>
      _chapterStreams[bookId];

  void _emitChapterStream(int bookId, int chapterCount, bool streaming) {
    if (_disposed) return;
    final state = (
      bookId: bookId,
      chapterCount: chapterCount,
      streaming: streaming,
    );
    if (streaming) {
      _chapterStreams[bookId] = state;
    } else {
      _chapterStreams.remove(bookId);
    }
    if (!_chapterStreamController.isClosed) {
      _chapterStreamController.add(state);
    }
  }

  /// Whether the user enabled per-source request delay (Slow mode) for [sourceId].
  Future<bool> isSlowMode(String sourceId) async {
    final Object repo = registry.repository;
    if (repo is! WasmSourceBackend) return false;
    try {
      final settings = await repo.getSettings(sourceId);
      for (final entry in settings) {
        if (entry.key == _requestDelaySettingKey) {
          return (int.tryParse(entry.value.trim()) ?? 0) > 0;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Incrementally sync streamed chapters for an in-library book into SQLite
  /// without revision collisions, broadcasting live updates to any open BookPage.
  Future<CatalogLink?> syncStreamedChapters(
    int bookId,
    String sourceId,
    BookDetails details, {
    required bool streaming,
  }) {
    final previous = _chapterSyncChains[bookId] ?? Future<void>.value();
    final completer = Completer<CatalogLink?>();
    final next = previous.then((_) async {
      try {
        if (_disposed) {
          completer.complete(null);
          return;
        }
        final current = await library.linkedCatalog(sourceId, details.book.url);
        if (_disposed || current == null || current.book.id != bookId) {
          _emitChapterStream(bookId, details.chapters.length, false);
          completer.complete(current);
          return;
        }
        var count = current.book.count;
        if (details.chapters.length > current.book.count) {
          final saved = await library.refreshLinked(
            bookId,
            current.revision,
            sourceId,
            details,
          );
          forget(bookId);
          count = saved.book.count;
        }
        _emitChapterStream(bookId, count, streaming);
        final refreshed = await library.linkedCatalog(
          sourceId,
          details.book.url,
        );
        completer.complete(refreshed ?? current);
      } catch (_) {
        if (!streaming) {
          _emitChapterStream(bookId, details.chapters.length, false);
        }
        completer.complete(null);
      }
    });
    _chapterSyncChains[bookId] = next.whenComplete(() {
      if (identical(_chapterSyncChains[bookId], next)) {
        _chapterSyncChains.remove(bookId);
      }
    });
    return completer.future;
  }

  /// Continue an in-flight progressive chapter stream directly into SQLite
  /// when a user saves a book mid-stream or navigates into BookPage.
  void continueStreamingToLibrary({
    required CatalogVisit visit,
    required String chaptersKey,
    required BookDetails initialDetails,
    required int nextPage,
    required int bookId,
  }) {
    if (_disposed || !_activeLibraryStreams.add(bookId)) return;
    unawaited(
      _runLibraryChapterStream(
        visit: visit,
        chaptersKey: chaptersKey,
        initialDetails: initialDetails,
        startPage: nextPage,
        bookId: bookId,
      ),
    );
  }

  Future<void> _runLibraryChapterStream({
    required CatalogVisit visit,
    required String chaptersKey,
    required BookDetails initialDetails,
    required int startPage,
    required int bookId,
  }) async {
    final chapters = List<RemoteChapter>.of(initialDetails.chapters);
    final seen = <Uri>{for (final c in chapters) c.url};
    var page = startPage;
    var stalePages = 0;
    var lastSynced = chapters.length;
    var batchesSinceSync = 0;
    var sequentialOnly = await isSlowMode(visit.source.id);
    var rateLimitRetries = 0;
    bool active() {
      if (_disposed) return false;
      final installed = registry.find(visit.source.id);
      return installed != null &&
          installed.enabled &&
          installed.source.sha256 == visit.source.sha256;
    }

    BookDetails buildDetails() => (
      book: initialDetails.book,
      summary: initialDetails.summary,
      genres: initialDetails.genres,
      publicationStatus: initialDetails.publicationStatus,
      chapters: List<RemoteChapter>.unmodifiable(chapters),
    );

    _emitChapterStream(bookId, chapters.length, true);
    try {
      while (active()) {
        if (page >= 4) {
          await Future<void>.delayed(const Duration(milliseconds: 180));
          if (!active()) break;
        }
        final batchSize = (!sequentialOnly && page >= 3) ? 2 : 1;
        final pages = [for (var i = 0; i < batchSize; i++) page + i];
        final selection = (current: active, whilePresented: active);
        final results =
            await Future.wait<({ChapterBatch? batch, Object? error})>([
              for (final p in pages)
                visit
                    .loadChapterPage(chaptersKey, p, selection: selection)
                    .then<({ChapterBatch? batch, Object? error})>(
                      (b) => (batch: b, error: null),
                      onError: (Object err) => (batch: null, error: err),
                    ),
            ]);
        if (!active()) break;
        var done = false;
        Object? batchError;
        for (var i = 0; i < pages.length; i++) {
          final outcome = results[i];
          if (outcome.error != null) {
            batchError = outcome.error;
            break;
          }
          final batch = outcome.batch!;
          final before = chapters.length;
          for (final item in batch.chapters) {
            if (seen.add(item.url)) chapters.add(item);
          }
          page = pages[i] + 1;
          rateLimitRetries = 0;
          if (pages[i] > 1 && chapters.length == before) {
            stalePages++;
          } else {
            stalePages = 0;
          }
          if (!batch.hasNext || stalePages >= 3) {
            done = true;
            break;
          }
        }
        batchesSinceSync++;
        final shouldFlush =
            done ||
            batchesSinceSync >= 2 ||
            chapters.length - lastSynced >= 100;
        if (shouldFlush) {
          final updated = buildDetails();
          visit.cacheDetails(updated, persist: done);
          if (done) unawaited(visit.persistDetails(updated));
          await syncStreamedChapters(
            bookId,
            visit.source.id,
            updated,
            streaming: !done,
          );
          lastSynced = chapters.length;
          batchesSinceSync = 0;
        }
        if (done) break;
        if (batchError != null) {
          final issue = SourceFailure.reason(batchError);
          if (issue == SourceIssue.rateLimited && rateLimitRetries < 3) {
            sequentialOnly = true;
            final wait = Duration(seconds: 2 << rateLimitRetries);
            rateLimitRetries++;
            await Future<void>.delayed(wait);
            continue;
          }
          break;
        }
      }
    } finally {
      _activeLibraryStreams.remove(bookId);
      final finalDetails = buildDetails();
      if (chapters.length > lastSynced) {
        await syncStreamedChapters(
          bookId,
          visit.source.id,
          finalDetails,
          streaming: false,
        );
      } else {
        _emitChapterStream(bookId, chapters.length, false);
      }
    }
  }

  BookDetails? _cachedBookDetails(InstalledSource entry, Uri url) {
    final key = (entry, url);
    final hit = _bookDetailsCache.remove(key);
    if (hit != null) _bookDetailsCache[key] = hit;
    return hit;
  }

  void _storeBookDetails(InstalledSource entry, Uri url, BookDetails details) {
    final key = (entry, url);
    _bookDetailsCache.remove(key);
    _bookDetailsCache[key] = details;
    while (_bookDetailsCache.length > _maxCachedBooks) {
      _bookDetailsCache.remove(_bookDetailsCache.keys.first);
    }
  }

  void _invalidateBookDetails(InstalledSource entry, Uri url) {
    _bookDetailsCache.remove((entry, url));
  }

  bool _originMatches(Source source, Uri url) {
    final host = url.host.toLowerCase();
    final norm = host.startsWith('www.') ? host.substring(4) : host;
    for (final origin in source.effectiveOrigins) {
      final parsed = Uri.tryParse(origin);
      if (parsed == null) continue;
      final candidate = parsed.host.toLowerCase();
      final candidateNorm = candidate.startsWith('www.')
          ? candidate.substring(4)
          : candidate;
      if (parsed.scheme == url.scheme &&
          parsed.port == url.port &&
          candidateNorm == norm) {
        return true;
      }
    }
    return false;
  }

  InstalledSource _authorized(String id, Uri url) {
    final entry = registry.find(id);
    if (_disposed || entry == null || !entry.enabled) {
      throw const SourceFailure(SourceIssue.disabled);
    }
    if (!_originMatches(entry.source, url)) {
      throw const SourceFailure(SourceIssue.origin);
    }
    return entry;
  }

  void _recheck(InstalledSource entry, Uri url) {
    if (!identical(entry, _authorized(entry.source.id, url))) {
      throw const SourceFailure(SourceIssue.changed);
    }
  }

  CatalogSelection _bindSelection(
    InstalledSource entry,
    CatalogSelection? selection,
  ) {
    final generation = _libraryGeneration;
    bool installed() =>
        !_disposed &&
        generation == _libraryGeneration &&
        identical(registry.find(entry.source.id), entry);
    return (
      current: () => installed() && selection?.current() != false,
      whilePresented: () => installed() && selection?.whilePresented() != false,
    );
  }

  Future<String> _read(
    InstalledSource entry,
    RemoteChapter chapter,
    CatalogSelection? selection,
  ) {
    final reader = catalog;
    if (reader is! ScopedCatalog) return reader.read(entry.source, chapter);
    return reader.read(
      entry.source,
      chapter,
      selection: _bindSelection(entry, selection),
    );
  }

  Future<BookDetails> _details(
    InstalledSource entry,
    RemoteBook book,
    CatalogSelection? selection,
  ) {
    final reader = catalog;
    if (reader is! ScopedCatalog) return reader.details(entry.source, book);
    return reader.details(
      entry.source,
      book,
      selection: _bindSelection(entry, selection),
    );
  }

  Future<BookInfoResult> _bookInfo(
    InstalledSource entry,
    RemoteBook book,
    CatalogSelection? selection,
  ) {
    final reader = catalog as ProgressiveCatalog;
    return reader.bookInfo(
      entry.source,
      book,
      selection: _bindSelection(entry, selection),
    );
  }

  Future<ChapterBatch> _chapterPage(
    InstalledSource entry,
    String chaptersKey,
    int page,
    CatalogSelection? selection,
  ) {
    final reader = catalog as ProgressiveCatalog;
    return reader.chapterPage(
      entry.source,
      chaptersKey,
      page,
      selection: _bindSelection(entry, selection),
    );
  }

  Future<LinkedBook> _linked(int id) async {
    if (_cachedId == id && _cached != null) return _cached!;
    final generation = _libraryGeneration;
    final record = await library.linkedBook(id);
    if (record == null || generation != _libraryGeneration || _disposed) {
      throw _missingSource;
    }
    _cached = record;
    _cachedId = id;
    return record;
  }

  void forgetLibrary() {
    _libraryGeneration++;
    _cachedId = null;
    _cached = null;
    _bookDetailsCache.clear();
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
    List<RemoteChapter> selection, {
    CatalogTarget? existing,
  }) async {
    await registry.load();
    final entry = _installation(source, details.book.url);
    final book = existing == null
        ? await library.addSource(source.id, details)
        : (await library.refreshLinked(
            existing.bookId,
            existing.revision,
            source.id,
            details,
          )).book;
    if (book == null) {
      throw const SourceFailure(
        SourceIssue.changed,
        operation: SourceOperation.catalog,
      );
    }
    forget(book.id);
    if (selection.isNotEmpty) {
      final stored = await _linked(book.id);
      _recheck(entry, details.book.url);
      if (stored.sourceId != source.id ||
          stored.details.book.url != details.book.url ||
          stored.revision != (existing?.revision ?? 0)) {
        throw const SourceFailure(
          SourceIssue.changed,
          operation: SourceOperation.catalog,
        );
      }
      final urls = selection.map((e) => e.url).toSet();
      await download(book, [
        for (final entry in stored.byIndex.entries)
          if (urls.contains(entry.value.url)) entry.key,
      ]);
    }
    return _cover(
      book,
      entry,
      details.book.url,
      expectedRevision: existing?.revision ?? 0,
    );
  }

  /// Synchronous RAM lookup for a previously loaded catalog cover thumbnail.
  Uint8List? cachedCover(Source source, Uri book) {
    final renderer = _renderer;
    if (covers == null || renderer == null || _disposed) return null;
    final entry = registry.find(source.id);
    if (entry == null || !entry.enabled || !identical(entry.source, source)) {
      return null;
    }
    return covers!.cachedPreview(entry, book, renderer);
  }

  Future<Uint8List?> previewCover(
    Source source,
    Uri book, {
    bool Function()? visible,
  }) async {
    final renderer = _renderer;
    if (covers == null || renderer == null || _disposed) return null;
    try {
      await registry.load();
      // The book is a cache key, which need not be a network address.
      final entry = _installation(source, source.base);
      bool current() =>
          !_disposed &&
          (visible?.call() ?? true) &&
          identical(registry.find(source.id), entry);
      return await covers!.preview(entry, book, renderer, current);
    } on SourceFailure {
      return null;
    }
  }

  Future<Book> _cover(
    Book book,
    InstalledSource entry,
    Uri url, {
    bool Function()? cancelled,
    int? expectedRevision,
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
      final record = (await library.refreshTargets([book.id])).firstOrNull;
      if (record == null ||
          record.bookId != book.id ||
          record.sourceId != source.id ||
          record.book.url != url ||
          (expectedRevision != null && record.revision != expectedRevision) ||
          cancelled?.call() == true) {
        return book;
      }
      _recheck(entry, url);
      final bytes = await cache
          .fetch(source, image)
          .timeout(const Duration(seconds: 30));
      if (bytes == null || cancelled?.call() == true) return book;
      _recheck(entry, url);
      return await library.saveCover(book.id, record.revision, image, bytes);
    } catch (_) {
      // Artwork must never prevent saving or updating the text.
      return book;
    }
  }

  Future<void> download(Book book, Iterable<int> indices) async {
    final selected = indices.toList();
    if (selected.isNotEmpty) await queue.add(book.id, selected);
  }

  /// Only the reader's explicit Download action comes here. A negotiated
  /// chapter needs its own reviewed download recipe, never a fallback job.
  Future<ReaderDownload> downloadImageChapter({
    required Source source,
    required Uri bookUrl,
    required Uri chapterUrl,
    required int bookId,
    required int revision,
    required int ordinal,
    required bool Function() current,
  }) async {
    const changed = SourceFailure(SourceIssue.changed);
    if (!current() || source.mayHaveContent || source.metadataOnly) {
      throw changed;
    }
    final entry = _installation(source, bookUrl);
    final generation = _libraryGeneration;
    Future<Book> reviewedBook() async {
      if (!current()) throw changed;
      final mapping = await library.linkedCatalog(
        source.id,
        bookUrl,
        chapterUrl: chapterUrl,
      );
      if (!current() ||
          generation != _libraryGeneration ||
          mapping == null ||
          mapping.book.id != bookId ||
          mapping.revision != revision ||
          mapping.ordinal != ordinal) {
        throw changed;
      }
      _recheck(entry, chapterUrl);
      return mapping.book;
    }

    final heading = await library.headingAt(bookId, ordinal);
    if (!current() || heading == null) throw changed;
    final index = queue.pending;
    final pending =
        !heading.available &&
        (await index?.pendingChapters(bookId))?.contains(ordinal) == true;
    final book = await reviewedBook();
    if (heading.available) return ReaderDownload.downloaded;
    if (pending) {
      await queue.load();
    } else {
      await download(book, [ordinal]);
    }
    // The worker may already have saved this chapter or stopped. Another
    // chapter of the same book is not evidence that this one is queued.
    if (!current()) throw changed;
    final remaining = await index?.pendingChapters(bookId);
    if (!current() || generation != _libraryGeneration) throw changed;
    _recheck(entry, chapterUrl);
    final job = queue.jobs.where((job) => job.bookId == bookId).firstOrNull;
    if (job == null || remaining?.contains(ordinal) == false) {
      final latest = await library.headingAt(bookId, ordinal);
      await reviewedBook();
      if (latest?.available == true) return ReaderDownload.downloaded;
      throw const DownloadException(DownloadIssue.stale);
    }
    if (queue.issue case final issue?) throw DownloadException(issue);
    return switch (job.state) {
      DownloadState.paused => throw const DownloadException(
        DownloadIssue.paused,
      ),
      DownloadState.failed => throw DownloadException(switch (job.failure) {
        DownloadFailure.changed => DownloadIssue.stale,
        DownloadFailure.storage => DownloadIssue.storage,
        DownloadFailure.verification => DownloadIssue.verification,
        _ => DownloadIssue.unavailable,
      }),
      DownloadState.queued =>
        pending ? ReaderDownload.pending : ReaderDownload.queued,
    };
  }

  Future<LinkedSelection?> chapterLinks(int id, List<int> ordinals) async {
    final generation = _libraryGeneration;
    if (_disposed) throw _missingSource;
    final owner = library;
    final LinkedSelection? result;
    if (owner is LinkedChapterReader && ordinals.length <= 256) {
      result = await (owner as LinkedChapterReader).linkedChapterWindow(
        id,
        ordinals,
      );
    } else {
      // Keep a large explicit batch on a single revision, including on hosts
      // which only support the complete linked catalog.
      final book = await owner.linkedBook(id);
      result = book == null
          ? null
          : (
              sourceId: book.sourceId,
              revision: book.revision,
              byIndex: {
                for (final ordinal in ordinals) ordinal: ?book.byIndex[ordinal],
              },
            );
    }
    if (generation != _libraryGeneration || _disposed) {
      throw const SourceFailure(SourceIssue.changed);
    }
    return result;
  }

  /// The feed only needs to know which local rows can be queued.
  Future<Set<int>> mappedChapters(int id, Iterable<int> indices) async {
    final ordinals = indices.toSet();
    if (ordinals.isEmpty) return const {};
    final result = await chapterLinks(id, ordinals.toList(growable: false));
    return result?.byIndex.keys.toSet() ?? const {};
  }

  Future<void> readNow(
    int id,
    int index,
    bool Function() active, {
    bool Function()? whilePresented,
    SourceIssue? missing,
    String? expectedSourceId,
    String? expectedTitle,
    ChapterInfo? checkedHeading,
    ({
      Source source,
      int revision,
      Uri url,
      String text,
      void Function(String) preview,
    })?
    renderedChapter,
    ({Source source, int revision, Uri chapter})? prose,
    Future<bool> Function(ActiveBookLink, Source, RemoteChapter)? openPages,
  }) async {
    if (!active()) return;
    final generation = _libraryGeneration;
    // A downloaded chapter stays readable even when the provider is disabled.
    // ReaderPage has already made this indexed lookup for the current turn.
    final heading = checkedHeading ?? await library.headingAt(id, index);
    if (!active()) return;
    if (_disposed || generation != _libraryGeneration) throw _missingSource;
    if (heading == null) {
      throw SourceFailure(missing ?? SourceIssue.chapterMissing);
    }
    if (expectedTitle != null && heading.title != expectedTitle) {
      throw const SourceFailure(SourceIssue.changed);
    }
    if (heading.available && renderedChapter == null) return;
    final link = await chapterLinks(id, [index]);
    if (!active()) return;
    if (link == null) throw SourceFailure(missing ?? SourceIssue.noLink);
    if (expectedSourceId != null && link.sourceId != expectedSourceId) {
      throw const SourceFailure(SourceIssue.changed);
    }
    final chapter = link.byIndex[index];
    if (chapter == null) {
      throw SourceFailure(missing ?? SourceIssue.chapterMissing);
    }
    if (chapter.title != heading.title) {
      throw const SourceFailure(SourceIssue.changed);
    }
    if (!active()) return;
    await registry.load();
    if (!active()) return;
    if (_disposed || generation != _libraryGeneration) throw _missingSource;
    final entry = _authorized(link.sourceId, chapter.url);
    if (renderedChapter != null &&
        (!identical(entry.source, renderedChapter.source) ||
            link.revision != renderedChapter.revision ||
            chapter.url != renderedChapter.url ||
            entry.source.adult ||
            entry.source.illustratedOnly)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    if (renderedChapter != null) {
      // This is already the guest's parsed, reviewed response. A second
      // catalog call could fetch different text or start a login challenge.
      final text = renderedChapter.text;
      if (text.trim().isEmpty) {
        throw const SourceFailure(SourceIssue.invalidResponse);
      }
      _recheck(entry, chapter.url);
      if (heading.available) {
        renderedChapter.preview(text);
      } else {
        // The SQLite owner checks the revision, ordinal, URL and existing
        // availability in the same transaction as the write.
        await library.storeLinked(id, link.revision, index, chapter.url, text);
      }
      return;
    }
    Future<void> showPages() async {
      if (openPages == null) {
        throw const SourceFailure(SourceIssue.illustratedChapter);
      }
      final owner = (await library.bookLinks(id)).active;
      if (!active()) return;
      if (_disposed || generation != _libraryGeneration) throw _missingSource;
      if (owner == null ||
          owner.sourceId != entry.source.id ||
          owner.revision != link.revision ||
          !owner.mapped.contains(index)) {
        throw const SourceFailure(SourceIssue.changed);
      }
      _recheck(entry, chapter.url);
      final opened = await openPages(owner, entry.source, chapter);
      if (!active()) return;
      _recheck(entry, chapter.url);
      if (generation != _libraryGeneration) throw _missingSource;
      if (!opened) throw const SourceFailure(SourceIssue.illustratedChapter);
    }

    // Reading a comic never starts, resumes or waits for an offline job.
    if (prose != null) {
      if (!identical(prose.source, entry.source) ||
          prose.revision != link.revision ||
          prose.chapter != chapter.url) {
        throw const SourceFailure(SourceIssue.changed);
      }
    } else if (entry.source.illustratedOnly) {
      return showPages();
    }
    final String text;
    try {
      text = await _read(entry, chapter, (
        current: active,
        whilePresented: whilePresented ?? active,
      ));
    } catch (error) {
      if (!active()) return;
      if (_disposed || generation != _libraryGeneration) throw _missingSource;
      _recheck(entry, chapter.url);
      // Legacy and mixed catalogs may disclose images only on chapter access.
      if (prose != null ||
          error is! SourceFailure ||
          error.issue != SourceIssue.illustratedChapter) {
        rethrow;
      }
      return showPages();
    }
    if (!active()) return;
    if (_disposed || generation != _libraryGeneration) throw _missingSource;
    _recheck(entry, chapter.url);
    await library.storeLinked(id, link.revision, index, chapter.url, text);
  }

  /// Never wake the queue, bypass a paused book, or use stale source metadata.
  Future<void> preloadNext(
    int id,
    int index,
    String sourceId, {
    required bool Function() active,
    required Future<bool> Function() onWifi,
  }) async {
    final reader = catalog;
    if (reader is! QuietChapterCatalog || !active() || _disposed) return;
    await registry.load();
    if (!active() || _disposed) return;
    final entry = registry.find(sourceId);
    if (entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        entry.source.illustratedOnly) {
      return;
    }
    await queue.load();
    bool allowed() =>
        !_disposed &&
        active() &&
        identical(registry.find(sourceId), entry) &&
        queue.issue == null &&
        !queue.jobs.any((job) => job.bookId == id);
    if (!allowed()) return;
    final linked = await chapterLinks(id, [index]);
    if (!allowed() || linked == null || linked.sourceId != sourceId) return;
    final chapter = linked.byIndex[index];
    if (chapter == null) return;
    Future<bool> permitted() async {
      if (!allowed() || !await onWifi() || !allowed()) return false;
      _recheck(entry, chapter.url);
      return true;
    }

    final text = await (reader as QuietChapterCatalog).readQuietly(
      entry.source,
      chapter,
      permitted,
    );
    if (text == null || text.isEmpty || !await permitted()) return;
    await library.storeLinked(id, linked.revision, index, chapter.url, text);
  }

  Future<void> evict(int id, int index) => evictMany(id, {index});

  Future<Future<void> Function()> reviewEviction(
    int id,
    Set<int> indices, {
    required String? readRevision,
  }) async {
    final generation = _libraryGeneration;
    void requireCurrent() {
      if (_disposed || generation != _libraryGeneration) {
        throw const DownloadException(DownloadIssue.stale);
      }
    }

    requireCurrent();
    final selected = Set<int>.unmodifiable(indices);
    final Future<void> Function() apply;
    if (queue.reviewsChapters ||
        readRevision != null ||
        library is ReviewedChapters) {
      apply = await queue.reviewEviction(id, selected, readRevision);
    } else {
      apply = () => evictMany(id, selected);
    }
    requireCurrent();
    var used = false;
    return () async {
      requireCurrent();
      if (used) throw const DownloadException(DownloadIssue.stale);
      used = true;
      await apply();
    };
  }

  /// Legacy preview stores have neither a catalog revision nor a reviewed
  /// queue. Active stores must evict the copies and pending jobs atomically.
  Future<void> evictMany(int id, Set<int> indices) async {
    if (queue.reviewsChapters || library is ReviewedChapters) {
      throw const DownloadException(DownloadIssue.unavailable);
    }
    final link = await _linked(id);
    final urls = [
      for (final index in indices)
        if (link.byIndex[index] case final chapter?) chapter.url,
    ];
    if (urls.length != indices.length) {
      throw const SourceFailure(SourceIssue.removeUnavailable);
    }
    await queue.exclude(id, indices);
    await library.evictLinked(id, link.revision, urls);
  }

  Future<RefreshReport> refreshAll({
    Iterable<int>? bookIds,
    bool Function()? cancelled,
    Future<void>? Function()? waitIfPaused,
    void Function(int current, int total)? progress,
    void Function(int count)? skipped,
    RefreshReview? review,
    List<RefreshProblem>? retry,
  }) async {
    bool stopped() => _disposed || cancelled?.call() == true;
    if (stopped()) return (added: 0, failed: 0, checked: 0);
    final reviewedTargets = retry == null ? null : review?._select(retry);
    if (retry != null && reviewedTargets == null) {
      throw const SourceFailure(SourceIssue.changed);
    }
    final selected =
        reviewedTargets?.keys ?? bookIds ?? await library.linkedIds();
    final books = selected.toSet().toList(growable: false);
    final Object owner = library;
    final bulk = owner is BulkRefreshLibrary ? owner : null;
    const pageSize = 128;
    int added = 0, failed = 0, checked = 0, omitted = 0;
    for (var start = 0; start < books.length; start += pageSize) {
      if (stopped()) break;
      final end = (start + pageSize).clamp(0, books.length);
      final ids = books.sublist(start, end);
      final page =
          await (bulk?.bulkRefreshTargets(ids) ?? library.refreshTargets(ids));
      // Local, paused and recently unlinked books all advance selection progress.
      final targets = {for (final target in page) target.bookId: target};
      for (var index = start; index < end; index++) {
        // A current provider call can commit its result. Hold the next book
        // until the same run resumes, then recheck session and cancellation.
        while (!stopped()) {
          final pause = waitIfPaused?.call();
          if (pause == null) break;
          await pause;
        }
        if (stopped()) break;
        final bookId = books[index];
        final current = targets[bookId];
        final target =
            reviewedTargets == null || reviewedTargets[bookId] == current
            ? current
            : null;
        var excluded = target == null;
        var failedThisBook = false;
        if (target != null) {
          try {
            final count = await _refresh(target, stopped, bulk: bulk);
            excluded = count == null;
            added += count ?? 0;
          } catch (error) {
            if (stopped()) break;
            failed++;
            failedThisBook = true;
            review?._failure(target, error);
          }
        }
        if (stopped()) break;
        if (!failedThisBook) review?._rows.remove(bookId);
        if (excluded) {
          omitted++;
          skipped?.call(omitted);
        } else {
          checked++;
        }
        progress?.call(index + 1, books.length);
      }
    }
    return (added: added, failed: failed, checked: checked);
  }

  Future<int> refresh(int id, {bool Function()? cancelled}) async {
    bool stopped() => _disposed || cancelled?.call() == true;
    if (stopped()) return 0;
    final target = (await library.refreshTargets([id])).firstOrNull;
    if (stopped()) return 0;
    if (target == null || target.bookId != id) throw _missingSource;
    return await _refresh(target, stopped) ?? 0;
  }

  Future<int?> _refresh(
    RefreshTarget target,
    bool Function() stopped, {
    BulkRefreshLibrary? bulk,
  }) async {
    await registry.load();
    if (stopped()) return 0;
    final book = target.book;
    final entry = _authorized(target.sourceId, book.url);
    bool current() => !stopped();
    if (catalog is ProgressiveCatalog) {
      if (bulk != null && _activeLibraryStreams.contains(target.bookId)) {
        // Already streaming chapters for this book (e.g. from DetailsPage
        // handoff); skip duplicate network requests during bulk updates.
        return 0;
      }
      return _refreshProgressive(target, entry, stopped, bulk: bulk);
    }
    final BookDetails latest;
    try {
      latest = await _details(entry, book, (
        current: current,
        whilePresented: current,
      ));
    } catch (_) {
      if (stopped()) return 0;
      rethrow;
    }
    if (stopped()) return 0;
    _recheck(entry, book.url);
    if (book.url != latest.book.url) {
      throw const SourceFailure(SourceIssue.changed);
    }
    if (bulk != null) {
      // A pause, unlink or source change while the provider was responding
      // must not publish that response or enqueue its new chapters.
      final current = await bulk.bulkRefreshTargets([target.bookId]);
      if (stopped()) return 0;
      if (current.singleOrNull != target) return null;
      _recheck(entry, book.url);
    }
    final repo = library;
    final enqueue =
        repo is RefreshDownloads && downloadNewChapters?.call() == true;
    final refreshBook = enqueue
        ? (repo as RefreshDownloads).refreshAndDownload
        : repo.refreshLinked;
    final saved = await refreshBook(
      target.bookId,
      target.revision,
      target.sourceId,
      latest,
    );
    forget(target.bookId);
    if (enqueue && saved.added > 0 && !_disposed) {
      // Only wake runnable jobs. A paused queue stays paused.
      await queue.retry();
    }
    await _cover(
      saved.book,
      entry,
      latest.book.url,
      cancelled: stopped,
      expectedRevision: target.revision,
    );
    return saved.added;
  }

  Future<int?> _refreshProgressive(
    RefreshTarget target,
    InstalledSource entry,
    bool Function() stopped, {
    BulkRefreshLibrary? bulk,
  }) async {
    bool current() => !stopped();
    final selection = (current: current, whilePresented: current);
    final info = await _bookInfo(entry, target.book, selection);
    if (stopped()) return 0;
    _recheck(entry, target.book.url);
    if (target.book.url != info.details.book.url) {
      throw const SourceFailure(SourceIssue.changed);
    }
    final baseDetails = info.details;
    final chaptersKey = info.chaptersKey;
    final chapters = List<RemoteChapter>.of(baseDetails.chapters);
    final seen = <Uri>{for (final c in chapters) c.url};
    var totalAdded = 0;
    var currentRevision = target.revision;
    var hasCommitted = false;
    final repo = library;
    final enqueue =
        repo is RefreshDownloads && downloadNewChapters?.call() == true;
    final refreshBook = enqueue
        ? (repo as RefreshDownloads).refreshAndDownload
        : repo.refreshLinked;

    Future<bool> bulkStillValid() async {
      if (bulk == null) return true;
      final latest = await bulk.bulkRefreshTargets([target.bookId]);
      if (stopped()) return false;
      final match = latest.singleOrNull;
      if (match == null ||
          match.bookId != target.bookId ||
          match.sourceId != target.sourceId ||
          match.book.url != target.book.url ||
          match.revision != currentRevision) {
        return false;
      }
      _recheck(entry, target.book.url);
      return true;
    }

    Future<Book?> commit(BookDetails details, {required bool streaming}) async {
      if (!await bulkStillValid()) return null;
      final saved = await refreshBook(
        target.bookId,
        currentRevision,
        target.sourceId,
        details,
      );
      hasCommitted = true;
      forget(target.bookId);
      totalAdded += saved.added;
      final refreshed = await library.linkedCatalog(
        target.sourceId,
        details.book.url,
      );
      if (refreshed != null && refreshed.book.id == target.bookId) {
        currentRevision = refreshed.revision;
      }
      _emitChapterStream(target.bookId, saved.book.count, streaming);
      if (enqueue && saved.added > 0 && !_disposed) {
        await queue.retry();
      }
      return saved.book;
    }

    if (chaptersKey.isEmpty) {
      final savedBook = await commit(baseDetails, streaming: false);
      if (savedBook == null) return stopped() ? 0 : null;
      _storeBookDetails(entry, baseDetails.book.url, baseDetails);
      await _cover(
        savedBook,
        entry,
        baseDetails.book.url,
        cancelled: stopped,
        expectedRevision: currentRevision,
      );
      return totalAdded;
    }

    var page = 1;
    var stalePages = 0;
    var lastCommitted = 0;
    var batchesSinceCommit = 0;
    var sequentialOnly = await isSlowMode(target.sourceId);
    var rateLimitRetries = 0;
    Book? lastBook;
    var bulkAborted = false;
    final claimedStream = _activeLibraryStreams.add(target.bookId);
    _emitChapterStream(target.bookId, chapters.length, true);
    try {
      while (!stopped()) {
        if (page >= 4) {
          await Future<void>.delayed(const Duration(milliseconds: 180));
          if (stopped()) break;
        }
        final batchSize = (!sequentialOnly && page >= 3) ? 2 : 1;
        final pages = [for (var i = 0; i < batchSize; i++) page + i];
        final results =
            await Future.wait<({ChapterBatch? batch, Object? error})>([
              for (final p in pages)
                _chapterPage(
                  entry,
                  chaptersKey,
                  p,
                  selection,
                ).then<({ChapterBatch? batch, Object? error})>(
                  (b) => (batch: b, error: null),
                  onError: (Object err) => (batch: null, error: err),
                ),
            ]);
        if (stopped()) break;
        var done = false;
        Object? batchError;
        for (var i = 0; i < pages.length; i++) {
          final outcome = results[i];
          if (outcome.error != null) {
            batchError = outcome.error;
            break;
          }
          final batch = outcome.batch!;
          final before = chapters.length;
          for (final item in batch.chapters) {
            if (seen.add(item.url)) chapters.add(item);
          }
          page = pages[i] + 1;
          rateLimitRetries = 0;
          if (pages[i] > 1 && chapters.length == before) {
            stalePages++;
          } else {
            stalePages = 0;
          }
          if (!batch.hasNext || stalePages >= 3) {
            done = true;
            break;
          }
        }
        batchesSinceCommit++;
        final shouldCommit =
            done ||
            batchesSinceCommit >= 2 ||
            chapters.length - lastCommitted >= 100;
        if (shouldCommit && chapters.isNotEmpty) {
          _recheck(entry, target.book.url);
          final updated = (
            book: baseDetails.book,
            summary: baseDetails.summary,
            genres: baseDetails.genres,
            publicationStatus: baseDetails.publicationStatus,
            chapters: List<RemoteChapter>.unmodifiable(chapters),
          );
          if (done) _storeBookDetails(entry, updated.book.url, updated);
          final saved = await commit(updated, streaming: !done);
          if (saved == null) {
            bulkAborted = true;
            break;
          }
          lastBook = saved;
          lastCommitted = chapters.length;
          batchesSinceCommit = 0;
        }
        if (done) break;
        if (batchError != null) {
          final issue = SourceFailure.reason(batchError);
          if (issue == SourceIssue.rateLimited && rateLimitRetries < 3) {
            sequentialOnly = true;
            final wait = Duration(seconds: 2 << rateLimitRetries);
            rateLimitRetries++;
            await Future<void>.delayed(wait);
            continue;
          }
          if (chapters.isEmpty) throw batchError;
          break;
        }
      }
      if (!bulkAborted &&
          chapters.isNotEmpty &&
          chapters.length > lastCommitted &&
          !stopped()) {
        _recheck(entry, target.book.url);
        final updated = (
          book: baseDetails.book,
          summary: baseDetails.summary,
          genres: baseDetails.genres,
          publicationStatus: baseDetails.publicationStatus,
          chapters: List<RemoteChapter>.unmodifiable(chapters),
        );
        final saved = await commit(updated, streaming: false);
        if (saved == null) {
          bulkAborted = true;
        } else {
          lastBook = saved;
        }
      } else if (!bulkAborted && lastBook == null && !stopped()) {
        final saved = await commit(baseDetails, streaming: false);
        if (saved == null) {
          bulkAborted = true;
        } else {
          lastBook = saved;
        }
      }
      if (bulkAborted && !hasCommitted) return stopped() ? 0 : null;
      if (lastBook != null && !stopped()) {
        await _cover(
          lastBook,
          entry,
          baseDetails.book.url,
          cancelled: stopped,
          expectedRevision: currentRevision,
        );
      }
      return totalAdded;
    } finally {
      if (claimedStream) _activeLibraryStreams.remove(target.bookId);
      _emitChapterStream(target.bookId, chapters.length, false);
    }
  }

  void dispose() {
    _disposed = true;
    _chapterStreams.clear();
    unawaited(_chapterStreamController.close());
    queue.dispose();
  }
}
