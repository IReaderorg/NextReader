import 'dart:async' show StreamController, Timer, unawaited;
import 'dart:math' show Random, min;
import 'dart:typed_data';

import '../features/library/domain/opds.dart';

import '../features/downloads/data/download_errors.dart';
import '../features/downloads/domain/linked_library.dart';
import '../features/downloads/domain/storage_cleanup.dart';
import '../features/library/domain/chapter_health.dart';
import '../features/library/domain/library.dart';
import '../features/library/domain/library_diagnostics.dart';
import '../features/library/domain/shelf/shelf_mutations.dart';
import '../features/library/domain/shelf/shelf_media.dart';
import '../features/library/domain/shelf/shelf_queries.dart';
import '../features/library/domain/shelf/shelf_view.dart';
import '../features/storage/domain/destination.dart';
import '../features/sources/domain/source.dart';
import '../platform/backup_schedule.dart';
import 'api_client.dart' as api;
import 'api_client_io.dart'
    if (dart.library.js_interop) 'picked_file_web.dart'
    as device
    show importNamedFile;
import 'reviewed_updates.dart';
import 'saved_media.dart';
import 'text_results.dart';
import 'wire.dart' as wire;
import 'engine.dart';
import 'picked_file.dart';
import 'picked_file_upload.dart'
    show isPortableBackupName, DocumentReadCancelled;
import '../features/library/domain/notebook.dart';
import '../features/migration/domain/migration.dart';
import '../features/statistics/domain/statistics.dart';

import '../features/library/domain/similar_titles.dart';

part 'native_similar.dart';
part 'native_statistics.dart';
part 'native_notebook.dart';
part 'native_sources.dart';
part 'native_shelf.dart';
part 'native_storage.dart';

LinkedLibrary createLibrary() => NativeLibrary();

/// File and Drive approvals must include the same counts and warnings.
BackupReport mapBackupReport(wire.RestoreReport result) => (
  added: result.added,
  duplicates: result.duplicates,
  unavailable: result.unavailable,
  quotes: result.quotes,
  reviews: result.reviews,
  translations: result.translations,
  warnings: [
    for (final notice in result.warnings)
      (
        kind: BackupNoticeKind.values.byName(notice.kind.name),
        count: notice.count,
      ),
  ],
);

class NativeLibrary
    with
        _NativeSimilar,
        _NativeNotebook,
        _NativeSources,
        _NativeStatistics,
        _NativeShelf,
        _NativeStorage
    implements
        LinkedLibrary,
        SelectedEpubExporter,
        BatchBookImporter,
        HistorySelectionRepository,
        ActivityWindowRepository,
        UpdateDismissalRepository,
        CoverAccentReader,
        RefreshDownloads,
        BulkRefreshLibrary,
        BookUpdatePolicyStore,
        CancellableOpdsCatalog,
        SavedOpdsCatalogs,
        LibraryDiagnosticsReader,
        LocalIssueStore,
        BookImageLayouts,
        ChapterImageReader,
        ChapterImagePreviewReader,
        PreparedChapterReader,
        ReaderPreloader,
        ReaderBookmarkStore,
        ChapterHeadingReader,
        ShelfCoverReader,
        ChapterStepReader,
        ChapterWindowReader,
        ReviewedChapters,
        CheckedReaderPositions,
        BackupArchive,
        CustomBackupRepository,
        IllustratedChapterRecovery,
        ImportedBookReader,
        CancellableBackupRestore,
        RestorableBackupArchive {
  NativeLibrary({this.database, this._saver = const DocumentSaver()})
    : _location = EngineDatabase(database);
  @override
  final DocumentSaver _saver;
  final String? database;
  final EngineDatabase _location;

  /// After pending operations finish, release cached handles for this path.
  Future<void> releaseIdleConnections() async =>
      api.releaseIdleLibrary(db: await _db);

  @override
  Future<String> get _db => _location.path;

  Future<BookUpdatePolicy> _updatePolicy(
    int id,
    Future<wire.BookUpdatePolicy> Function(String db) request,
  ) async {
    try {
      final policy = await request(await _db);
      if (policy.bookId != id) {
        throw const BookUpdateFailure(BookUpdateIssue.stale);
      }
      return (
        bookId: policy.bookId,
        revision: policy.revision,
        mode: BookUpdateMode.values.byName(policy.mode),
        intervalHours: policy.intervalHours,
      );
    } on BookUpdateFailure {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'update.invalid' => BookUpdateIssue.invalid,
        'update.stale' => BookUpdateIssue.stale,
        'update.limit' => BookUpdateIssue.limit,
        _ => BookUpdateIssue.storage,
      };
      Error.throwWithStackTrace(BookUpdateFailure(issue, error), stack);
    }
  }

  @override
  Future<BookUpdatePolicy> bookUpdatePolicy(int bookId) => _updatePolicy(
    bookId,
    (db) => api.bookUpdatePolicy(db: db, bookId: bookId),
  );

  @override
  Future<BookUpdatePolicy> setBookUpdatePolicy(BookUpdatePolicy policy) =>
      _updatePolicy(
        policy.bookId,
        (db) => api.setBookUpdatePolicy(
          db: db,
          policy: wire.BookUpdatePolicy(
            bookId: policy.bookId,
            revision: policy.revision,
            mode: policy.mode.name,
            intervalHours: policy.intervalHours,
          ),
        ),
      );

  final _issueChanges = StreamController<LocalIssueCounts>.broadcast(
    sync: true,
  );

  @override
  Stream<LocalIssueCounts> get issueChanges => _issueChanges.stream;

  @override
  Future<LocalIssueCounts> issueCounts({
    String action = 'load',
    LocalIssueCounts? expected,
    int framework = 0,
    int asynchronous = 0,
    int memory = 0,
  }) async {
    try {
      final result = await api.localIssueCounts(
        db: await _db,
        action: action,
        expected: expected?.revision,
        framework: framework,
        asynchronous: asynchronous,
        memory: memory,
      );
      final LocalIssueCounts counts = (
        enabled: result.enabled,
        revision: result.revision,
        framework: result.framework,
        asynchronous: result.asynchronous,
        memory: result.memory,
      );
      if (action == 'enable' || action == 'disable' || action == 'clear') {
        _issueChanges.add(counts);
      }
      return counts;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        error.toString() == 'diagnostics.stale'
            ? LocalIssueProblem.stale
            : LocalIssueProblem.unavailable,
        stack,
      );
    }
  }

  @override
  Future<LibraryDiagnostics> libraryDiagnostics({
    required bool checkIntegrity,
  }) async {
    final db = await _db;
    final view = await api.libraryDiagnostics(
      db: db,
      checkIntegrity: checkIntegrity,
    );
    final status =
        LibraryHealth.values.asNameMap()[view.status.name] ??
        LibraryHealth.unavailable;
    final totals = view.counts;
    return LibraryDiagnostics(
      status,
      schemaVersion: view.schemaVersion,
      runtime:
          totals != null &&
              (status == LibraryHealth.counted ||
                  status == LibraryHealth.healthy)
          ? await _runtimeDiagnostics(db)
          : null,
      counts: totals == null
          ? null
          : (
              books: totals.books,
              linkedBooks: totals.linkedBooks,
              chapters: totals.chapters,
              downloadedChapters: totals.downloadedChapters,
              unreadChapters: totals.unreadChapters,
              categories: totals.categories,
              queuedDownloads: totals.queuedDownloads,
            ),
    );
  }

  Future<LibraryRuntime?> _runtimeDiagnostics(String db) async {
    try {
      final work = await api.runtimeDiagnostics(db: db);
      return (
        databaseBytes: work.databaseBytes,
        walBytes: work.walBytes,
        queuedDownloads: work.queuedDownloads,
        pausedDownloads: work.pausedDownloads,
        failedDownloads: work.failedDownloads,
        queuedChapters: work.queuedChapters,
        pausedChapters: work.pausedChapters,
        failedChapters: work.failedChapters,
        queuedTranslations: work.queuedTranslations,
        runningTranslations: work.runningTranslations,
        completedTranslations: work.completedTranslations,
        failedTranslations: work.failedTranslations,
        cancelledTranslations: work.cancelledTranslations,
        translationsPaused: work.translationsPaused,
        sourceCacheFiles: work.sourceCacheFiles,
        sourceCacheBytes: work.sourceCacheBytes,
        sourceCacheTruncated: work.sourceCacheTruncated,
      );
    } catch (_) {
      // Older servers and timed-out probes can still supply library health.
      // Leave this snapshot unavailable until the next explicit refresh.
      return null;
    }
  }

  @override
  Book _book(wire.BookSummary value) => Book(
    id: value.id,
    title: value.title,
    author: value.author,
    count: value.chapterCount,
    unread: value.unread,
    downloaded: value.downloaded,
    chapter: value.chapter,
    progress: value.progress,
    hasCover: value.hasCover,
    favorite: value.favorite,
    pinned: value.pinned,
    archived: value.archived,
    lastRead: value.lastRead,
    isLocal: value.shelf?.isLocal ?? false,
    nextChapter: value.shelf?.nextChapter,
    sourceId: value.shelf?.sourceId,
    sourceLanguage: value.shelf?.sourceLanguage,
    fetchedAt: value.shelf?.fetchedAt ?? 0,
    publicationStatus: value.shelf?.publicationStatus ?? 0,
    lastUpdated: value.shelf?.lastUpdated ?? 0,
  );

  wire.ActivityQuery _activityQuery(
    bool history,
    int offset,
    int limit,
    ActivityFilter filter,
  ) {
    final trimmed = filter.search?.trim();
    return wire.ActivityQuery(
      history: history,
      offset: offset,
      limit: limit,
      scope: switch (filter.kind) {
        ActivityFilterKind.all => wire.ActivityScope.all,
        ActivityFilterKind.uncategorized => wire.ActivityScope.uncategorized,
        ActivityFilterKind.category => wire.ActivityScope.category,
      },
      categoryId: filter.categoryId,
      search: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      groupByNovel: filter.groupByNovel ? true : null,
      since: filter.since,
      until: filter.until,
    );
  }

  ChapterActivity _event(wire.Activity row) => (
    bookId: row.bookId,
    index: row.index,
    title: row.title,
    time: row.time,
    available: row.available,
    wasRead: row.wasRead,
  );

  @override
  Future<ActivityWindow> activityWindow({
    required bool history,
    required int offset,
    required int limit,
    required ActivityFilter filter,
  }) async {
    final page = await api.libraryActivityWindow(
      db: await _db,
      query: _activityQuery(history, offset, limit, filter),
    );
    return (
      events: page.events.map(_event).toList(growable: false),
      updates: [
        for (final item in page.updates)
          (
            bookId: item.bookId,
            index: item.index,
            revision: item.revision,
            bookmarked: item.bookmarked,
          ),
      ],
      books: page.books.map(_book).toList(growable: false),
      hasNextPage: page.hasNextPage,
    );
  }

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    final db = await _db;
    final rows = filter.isDefault
        ? await api.libraryActivity(
            db: db,
            history: history,
            offset: offset,
            limit: limit,
          )
        : await api.libraryActivityQuery(
            db: db,
            query: _activityQuery(history, offset, limit, filter),
          );
    return rows.map(_event).toList(growable: false);
  }

  @override
  Future<ActivityClearPreview> previewActivityClear({
    required bool history,
  }) async {
    try {
      final result = await api.previewActivityClear(
        db: await _db,
        history: history,
      );
      if (result.history != history) throw ActivityClearIssue.stale;
      return (history: history, count: result.count, revision: result.revision);
    } catch (error, stack) {
      if (error.toString() == 'activity.upgrade') {
        Error.throwWithStackTrace(ActivityClearIssue.upgrade, stack);
      }
      rethrow;
    }
  }

  @override
  Future<void> clearActivityReviewed(ActivityClearPreview preview) async {
    try {
      await api.clearActivityReviewed(
        db: await _db,
        preview: wire.ActivityClearPreview(
          history: preview.history,
          count: preview.count,
          revision: preview.revision,
        ),
      );
    } catch (error, stack) {
      if (error.toString() == 'activity.stale') {
        Error.throwWithStackTrace(ActivityClearIssue.stale, stack);
      }
      rethrow;
    }
  }

  @override
  Future<void> clearHistory({int? id}) async =>
      api.clearHistory(db: await _db, id: id);
  @override
  Future<void> removeHistoryEntry(int id, int index) async =>
      api.removeHistoryEntry(db: await _db, id: id, index: index);
  @override
  Future<void> changeReviewedUpdates(
    List<ReviewedUpdate> entries, {
    bool? read,
    bool? bookmarked,
  }) => _applyReviewedUpdates(
    entries,
    (db, rows) => api.changeReviewedUpdates(
      db: db,
      entries: rows,
      read: read,
      bookmarked: bookmarked,
    ),
  );

  @override
  Future<void> dismissReviewedUpdates(List<ReviewedUpdate> entries) =>
      _applyReviewedUpdates(
        entries,
        (db, rows) => api.dismissReviewedUpdates(db: db, entries: rows),
      );

  Future<void> _applyReviewedUpdates(
    List<ReviewedUpdate> entries,
    Future<void> Function(String db, List<wire.ReviewedUpdate> rows) apply,
  ) async {
    try {
      await apply(await _db, reviewedUpdateRows(entries));
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'updates.stale' => UpdateSelectionIssue.stale,
        'updates.upgrade' => UpdateSelectionIssue.upgrade,
        _ => null,
      };
      if (issue != null) Error.throwWithStackTrace(issue, stack);
      rethrow;
    }
  }

  @override
  Future<void> removeHistorySelected(
    List<ChapterActivity> entries, {
    required bool byBook,
  }) async => api.removeHistorySelected(
    db: await _db,
    entries: [
      for (final entry in entries)
        wire.HistorySelection(
          bookId: entry.bookId,
          index: entry.index,
          time: entry.time,
        ),
    ],
    byBook: byBook,
  );

  @override
  Future<void> clearUpdates() async => api.clearUpdates(db: await _db);
  @override
  Future<void> markRead(int id, int index, bool value) async =>
      api.markAsRead(db: await _db, id: id, index: index, value: value);

  @override
  Future<List<Book>> books() async =>
      (await api.listBooks(db: await _db)).map(_book).toList();

  OpdsSaved _savedCatalogs(wire.OpdsSaved data) =>
      (revision: data.revision, urls: List<String>.unmodifiable(data.urls));

  Never _catalogError(Object error, StackTrace stack) =>
      Error.throwWithStackTrace(switch (error.toString()) {
        'opds.stale' => OpdsSaveIssue.stale,
        'opds.invalid' => OpdsSaveIssue.invalid,
        'opds.limit' => OpdsSaveIssue.limit,
        'opds.unsupported' => OpdsSaveIssue.unsupported,
        _ => OpdsSaveIssue.storage,
      }, stack);

  @override
  Future<OpdsSaved?> savedCatalogs() async {
    try {
      final Future<wire.OpdsSaved?> request = api.opdsSaved(db: await _db);
      final data = await request;
      return data == null ? null : _savedCatalogs(data);
    } catch (error, stack) {
      _catalogError(error, stack);
    }
  }

  @override
  Future<OpdsSaved> changeSavedCatalog(
    String url, {
    required bool remove,
    required String revision,
  }) async {
    try {
      return _savedCatalogs(
        await api.opdsChangeSaved(
          db: await _db,
          url: url,
          remove: remove,
          revision: revision,
        ),
      );
    } catch (error, stack) {
      _catalogError(error, stack);
    }
  }

  @override
  Future<OpdsPage> browseOpds(String url) async =>
      _opdsPage(await api.browseOpds(url: url));

  OpdsPage _opdsPage(wire.OpdsPage page) => (
    title: page.title,
    next: page.next,
    entries: [
      for (final item in page.entries)
        (
          title: item.title,
          author: item.author,
          format: item.format,
          url: item.url,
          host: item.host,
        ),
    ],
  );

  static final _opdsRandom = Random.secure();

  OpdsRequest<T> _opdsRequest<T>(
    Future<T?> Function(String db, String id) run,
  ) {
    final id = List.generate(
      4,
      (_) => _opdsRandom.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0'),
    ).join();
    String? database;
    var stopped = false;
    var finished = false;

    Future<T?> start() async {
      try {
        final db = await _db;
        if (stopped) return null;
        database = db;
        return await run(db, id);
      } finally {
        finished = true;
      }
    }

    Future<void> cancel() async {
      if (stopped || finished) return;
      stopped = true;
      final db = database;
      if (db != null) {
        await api.cancelOpds(db: db, operationId: id);
      }
    }

    return (result: start(), cancel: cancel);
  }

  @override
  OpdsRequest<OpdsPage> browseRequest(String url) => _opdsRequest<OpdsPage>((
    db,
    id,
  ) async {
    final page = await api.browseOpdsRequest(db: db, url: url, operationId: id);
    return page == null ? null : _opdsPage(page);
  });

  @override
  OpdsRequest<Book> importRequest(OpdsEntry entry) => _opdsRequest<Book>(
    (db, id) => _importing<Book?>(() async {
      final result = await api.importOpdsRequest(
        db: db,
        url: entry.url,
        format: entry.format,
        title: entry.title,
        operationId: id,
      );
      return result == null ? null : _book(result);
    }),
  );

  Future<T> _importing<T>(Future<T> Function() request) async {
    try {
      return await request();
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'import.cbzInvalid' => BookImportIssue.damagedComic,
        'import.cbzLimit' => BookImportIssue.comicLimit,
        'import.cbzUnsupported' => BookImportIssue.unsupportedComic,
        'No readable text found. Run OCR on scanned PDFs before importing.' =>
          BookImportIssue.unsupportedScan,
        'This PDF is encrypted. Please import a copy without password protection.' =>
          BookImportIssue.protectedPdf,
        'This PDF exceeds the import limits.' => BookImportIssue.pdfLimit,
        'transfer.limit' => BookImportIssue.fileLimit,
        _ => null,
      };
      if (issue == null) rethrow;
      Error.throwWithStackTrace(BookImportFailure(issue, error), stack);
    }
  }

  @override
  Future<Book> importOpds(OpdsEntry entry) => _importing(
    () async => _book(
      await api.importOpds(
        db: await _db,
        url: entry.url,
        format: entry.format,
        title: entry.title,
      ),
    ),
  );

  Future<Book> _importStaged(String path, String name) => _importing(
    () async => _book(
      await device.importNamedFile(db: await _db, path: path, name: name),
    ),
  );

  Future<Book> _importBytes(String name, Uint8List data) => _importing(
    () async =>
        _book(await api.importUpload(db: await _db, name: name, bytes: data)),
  );

  @override
  Future<PickedBooks?> pickBooks() => pickLibraryBooks(
    local: (path) => _importing(() => importPath(path)),
    staged: _importStaged,
    bytes: _importBytes,
    single: () => importBook(),
  );

  @override
  Future<Book?> importBook({String? extension}) => _importing(
    () => pickLibraryDocument<Book>(
      backup: false,
      extension: extension,
      local: importPath,
      stagedBook: _importStaged,
      bytes: _importBytes,
    ),
  );

  Future<Book> importPath(String file) async =>
      _book(await api.importFile(db: await _db, path: file));

  @override
  Future<Book> saveBook(
    String title,
    String author,
    List<Chapter> chapters,
  ) async => _book(
    await api.saveBook(
      db: await _db,
      title: title,
      author: author,
      chapters: [
        for (final ch in chapters) wire.Chapter(title: ch.title, text: ch.text),
      ],
    ),
  );

  @override
  Future<ImportedBookDetails?> importedBookDetails(int bookId) async {
    final info = await api.importedBookDetails(db: await _db, bookId: bookId);
    if (info == null) return null;
    return (
      synopsis: info.synopsis,
      genres: List<String>.unmodifiable(info.genres),
      publisher: info.publisher,
      language: info.language,
      series: info.series,
    );
  }

  @override
  Future<Uint8List?> cover(int id) async => api.cover(db: await _db, id: id);

  @override
  Future<Uint8List?> shelfCover(int bookId, int maxWidth) async =>
      api.shelfCover(db: await _db, id: bookId, maxWidth: maxWidth);

  @override
  Future<int?> coverAccent(int id) async =>
      api.coverAccent(db: await _db, id: id);

  ChapterInfo _heading(wire.ChapterInfo ch) => (
    title: ch.title,
    bookmarked: ch.bookmarked,
    available: ch.available,
    wasRead: ch.wasRead,
    addedAt: ch.addedAt ?? 0.0,
    uploadedAtMs: ch.uploadedAtMs?.toInt(),
  );

  @override
  Future<({int index, String title})?> adjacentChapter(
    int bookId,
    int anchor, {
    required bool forward,
    required bool unreadOnly,
    required bool offlineOnly,
    required bool skipRepeat,
  }) async {
    try {
      final result = await api.adjacentChapter(
        db: await _db,
        bookId: bookId,
        anchor: anchor,
        forward: forward,
        unreadOnly: unreadOnly,
        offlineOnly: offlineOnly,
        skipRepeat: skipRepeat,
      );
      if (result == null) return null;
      if (result.bookId != bookId ||
          (forward ? result.index <= anchor : result.index >= anchor) ||
          unreadOnly && result.wasRead ||
          offlineOnly && !result.available) {
        throw ChapterStepIssue.stale;
      }
      return (index: result.index, title: result.title);
    } on ChapterStepIssue {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'chapterStep.upgrade' => ChapterStepIssue.upgrade,
        'collection.missing' || 'collection.stale' => ChapterStepIssue.stale,
        _ => ChapterStepIssue.unavailable,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }

  ReaderBookmark _readerBookmark(wire.ReaderBookmark value, int index) {
    if (value.revision.length != 64 ||
        value.total <= index ||
        value.total > 100000 ||
        !value.row.available) {
      throw ChapterFlagsIssue.unavailable;
    }
    return (
      row: _heading(value.row),
      total: value.total,
      revision: value.revision,
    );
  }

  @override
  Future<ReaderBookmark?> reviewReaderBookmark(int bookId, int index) =>
      _catalogOperation<ReaderBookmark?>(() async {
        if (bookId <= 0 ||
            bookId > 0xffffffff ||
            index < 0 ||
            index >= 100000) {
          throw ChapterFlagsIssue.unavailable;
        }
        final Future<wire.ReaderBookmark?> request = api.reviewReaderBookmark(
          db: await _db,
          bookId: bookId,
          index: index,
        );
        final item = await request;
        return item == null ? null : _readerBookmark(item, index);
      });

  @override
  Future<ReaderBookmark> changeReaderBookmark(
    int bookId,
    int index, {
    required bool value,
    required String revision,
  }) => _catalogOperation(() async {
    if (bookId <= 0 ||
        bookId > 0xffffffff ||
        index < 0 ||
        index >= 100000 ||
        revision.length != 64) {
      throw ChapterFlagsIssue.unavailable;
    }
    final result = await api.changeReaderBookmark(
      db: await _db,
      bookId: bookId,
      index: index,
      value: value,
      revision: revision,
    );
    if (result.revision == revision || result.row.bookmarked != value) {
      throw ChapterFlagsIssue.stale;
    }
    return _readerBookmark(result, index);
  });

  @override
  Future<ChapterInfo?> readHeading(int bookId, int index) async {
    final row = await api.chapterHeadingAt(
      db: await _db,
      id: bookId,
      index: index,
    );
    return row == null ? null : _heading(row);
  }

  @override
  Future<List<ChapterInfo>> contents(int id) async =>
      (await api.contents(db: await _db, id: id)).map(_heading).toList();

  @override
  Future<ChapterCatalog?> chapterCatalog(
    int bookId, {
    bool Function()? current,
  }) async {
    final window = await headingWindow(bookId, current: current);
    if (window == null) return null;
    return window.collect(current: current);
  }

  @override
  Future<ChapterHeadingWindow?> headingWindow(
    int bookId, {
    bool Function()? current,
  }) => _catalogOperation<ChapterHeadingWindow?>(() async {
    final db = await _db;
    _requireCurrent(current);
    // Older HTTP servers return null for unsupported operations.
    final Future<wire.ChapterCatalogWindow?> opening = api.openChapterCatalog(
      db: db,
      bookId: bookId,
    );
    final window = await opening;
    _requireCurrent(current);
    // Only a missing operation permits the legacy one-response catalog.
    final Future<wire.ChapterCatalog?>? legacy = window == null
        ? api.chapterCatalog(db: db, bookId: bookId)
        : null;
    final plan = legacy == null ? window?.catalog : await legacy;
    _requireCurrent(current);
    if (plan == null) return null;
    final total = window?.total ?? plan.rows.length;
    final rest = window?.rest ?? const <String>[];
    const pageSize = ChapterHeadingWindow.pageSize;
    if (total <= 0 ||
        total > 100000 ||
        (window != null &&
            (plan.rows.length != min(pageSize, total) ||
                rest.length != (total - 1) ~/ pageSize))) {
      throw ChapterFlagsIssue.unavailable;
    }
    var supportsBatch = true;
    return ChapterHeadingWindow(
      total: total,
      // A host with an unfamiliar stamp format still serves normal pages.
      stamps: rest.every((stamp) => stamp.length == 64) ? rest : const [],
      first: (
        rows: plan.rows.map(_heading).toList(growable: false),
        readRevision: plan.readRevision,
        bookmarkRevision: plan.bookmarkRevision,
      ),
      match: (search) => _catalogOperation<Map<int, ChapterInfo>?>(() async {
        final hits = await api.chapterCatalogMatches(
          db: db,
          query: wire.ChapterMatchQuery(
            bookId: bookId,
            readRevision: plan.readRevision,
            bookmarkRevision: plan.bookmarkRevision,
            term: search.term,
            ordinal: search.ordinal,
            unreadOnly: search.unreadOnly,
            bookmarkedOnly: search.bookmarkedOnly,
            offlineOnly: search.offlineOnly,
          ),
        );
        if (hits == null) return null;
        if (hits.length > pageSize) throw ChapterFlagsIssue.unavailable;
        final headings = <int, ChapterInfo>{};
        var last = -1;
        for (final hit in hits) {
          if (hit.index <= last ||
              hit.index >= total ||
              search.unreadOnly && hit.row.wasRead ||
              search.bookmarkedOnly && !hit.row.bookmarked ||
              search.offlineOnly && !hit.row.available) {
            throw ChapterFlagsIssue.stale;
          }
          headings[hit.index] = _heading(hit.row);
          last = hit.index;
        }
        return headings;
      }),
      read: (start, batch, active) => _catalogOperation(() async {
        _requireCurrent(active);
        final offset = start ~/ pageSize - 1;
        if (offset < 0 || offset >= rest.length || start % pageSize != 0) {
          throw ChapterFlagsIssue.stale;
        }
        // Only full-list consumers request batches. Long titles can shorten
        // a batch at a page boundary. Don't consume stamps for unread rows.
        final count = batch && supportsBatch
            ? min(ChapterHeadingWindow.batchPages, rest.length - offset)
            : 1;
        List<wire.ChapterInfo>? page;
        if (count > 1) {
          final Future<List<wire.ChapterInfo>?> request = api
              .chapterCatalogBatch(
                db: db,
                bookId: bookId,
                start: start,
                stamps: rest.sublist(offset, offset + count),
              );
          page = await request;
          _requireCurrent(active);
          if (page == null) supportsBatch = false;
        }
        final maxRows = min(
          total - start,
          (page == null ? 1 : count) * pageSize,
        );
        page ??= await api.chapterCatalogPage(
          db: db,
          bookId: bookId,
          start: start,
          stamp: rest[offset],
        );
        _requireCurrent(active);
        if (page.isEmpty ||
            page.length > maxRows ||
            (page.length != total - start && page.length % pageSize != 0)) {
          throw ChapterFlagsIssue.stale;
        }
        return page.map(_heading).toList(growable: false);
      }),
    );
  });

  static void _requireCurrent(bool Function()? current) {
    if (current?.call() == false) throw ChapterFlagsIssue.stale;
  }

  static Future<T> _catalogOperation<T>(Future<T> Function() request) async {
    try {
      return await request();
    } on ChapterFlagsIssue {
      rethrow;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        error.toString() == 'chapterFlags.stale'
            ? ChapterFlagsIssue.stale
            : ChapterFlagsIssue.unavailable,
        stack,
      );
    }
  }

  @override
  Future<ChapterFlagChange> changeChapterFlags(
    int bookId,
    List<int> indices, {
    required bool bookmark,
    required bool value,
    required String revision,
  }) async {
    // Native unsigned conversion would otherwise wrap an invalid ordinal.
    if (indices.any((index) => index < 0 || index > 0xffffffff)) {
      throw ChapterFlagsIssue.unavailable;
    }
    try {
      final update = await api.changeChapterFlags(
        db: await _db,
        bookId: bookId,
        indices: Uint32List.fromList(indices),
        bookmark: bookmark,
        value: value,
        revision: revision,
      );
      return (
        changed: List<int>.unmodifiable(update.changed),
        revision: update.revision,
      );
    } catch (error, stack) {
      Error.throwWithStackTrace(
        error.toString() == 'chapterFlags.stale'
            ? ChapterFlagsIssue.stale
            : ChapterFlagsIssue.unavailable,
        stack,
      );
    }
  }

  @override
  Future<PreloadedReading?> preloadReading(int id, int index) async {
    final result = await api.preloadReaderChapter(
      db: await _db,
      id: id,
      index: index,
    );
    if (result == null) return null;
    return (
      bookId: id,
      index: index,
      identity: result.identity,
      reading: _prepared(result.reading),
    );
  }

  @override
  Future<OpenedReading?> openPreloaded(PreloadedReading chapter) async {
    final result = await api.openPreloadedChapter(
      db: await _db,
      id: chapter.bookId,
      index: chapter.index,
      identity: chapter.identity,
    );
    if (result == null) return null;
    final position = result.position;
    return (
      reading: chapter.reading,
      position: position == null ? null : _position(position),
      translation: result.translation,
      translationUnavailable: result.translationUnavailable,
    );
  }

  @override
  Future<OpenedReading> openReading(int id, int index) async {
    final result = await api.openReaderChapter(
      db: await _db,
      id: id,
      index: index,
    );
    final saved = result.reading.position;
    return (
      reading: _prepared(result.reading),
      position: saved == null ? null : _position(saved),
      translation: result.translation,
      translationUnavailable: result.translationUnavailable,
    );
  }

  @override
  Future<PreparedReading> readPrepared(
    int id,
    int index, {
    void Function(ReaderPosition)? onPosition,
  }) async {
    final result = await api.readPreparedChapter(
      db: await _db,
      id: id,
      index: index,
    );
    if (result.position case final saved?) {
      onPosition?.call(_position(saved));
    }
    return _prepared(result);
  }

  PreparedReading _prepared(wire.PreparedChapter result) {
    final raw = (title: result.title, text: result.original);
    final display = result.display;
    final images = result.images;
    final offsets = result.highlightOffsets;
    return (
      original: raw,
      prepared: display == null ? raw : (title: result.title, text: display),
      highlightOffsets:
          offsets == null || offsets.isEmpty || offsets.length > 1000
          ? null
          : {
              for (final row in offsets)
                (row.startUtf16, row.endUtf16): row.preparedStartUtf16,
            },
      images: images == null
          ? null
          : (
              revision: images.revision,
              items: [
                for (final image in images.items)
                  (
                    sequence: image.sequence,
                    offset: image.offset,
                    preparedOffset: image.preparedOffset,
                    alt: image.alt,
                    width: image.width,
                    height: image.height,
                    bytes: image.bytes,
                  ),
              ],
            ),
    );
  }

  ImageBookLayoutState _bookLayout(wire.ImageBookLayoutState value) {
    final item = value.layout;
    if (value.revision.length != 64 ||
        item != null &&
            (!const {'ltr', 'rtl', 'webtoon'}.contains(item.mode) ||
                !const {'contain', 'width', 'height'}.contains(item.fit))) {
      throw ImageLayoutIssue.invalid;
    }
    return (
      revision: value.revision,
      layout: item == null
          ? null
          : (
              mode: item.mode,
              fit: item.fit,
              paired: item.paired,
              cover: item.cover,
              wide: item.wide,
            ),
    );
  }

  @override
  Future<ImageBookLayoutState?> imageBookLayout(int bookId) async {
    try {
      final Future<wire.ImageBookLayoutState?> request = api.imageBookLayout(
        db: await _db,
        bookId: bookId,
        incognito: false,
      );
      final state = await request;
      return state == null ? null : _bookLayout(state);
    } on ImageLayoutIssue {
      rethrow;
    } catch (_, stack) {
      Error.throwWithStackTrace(ImageLayoutIssue.unavailable, stack);
    }
  }

  @override
  Future<ImageBookLayoutState> saveImageBookLayout(
    int bookId,
    String revision,
    ImageBookLayout? layout, {
    required bool Function() current,
  }) async {
    try {
      final db = await _db;
      if (!current()) throw ImageLayoutIssue.stale;
      return _bookLayout(
        await api.saveImageBookLayout(
          db: db,
          bookId: bookId,
          revision: revision,
          incognito: false,
          layout: layout == null
              ? null
              : wire.ImageBookLayout(
                  mode: layout.mode,
                  fit: layout.fit,
                  paired: layout.paired,
                  cover: layout.cover,
                  wide: layout.wide,
                ),
        ),
      );
    } on ImageLayoutIssue {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'imageLayout.stale' => ImageLayoutIssue.stale,
        'imageLayout.invalid' => ImageLayoutIssue.invalid,
        _ => ImageLayoutIssue.unavailable,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }

  @override
  Future<Uint8List> readChapterImage(
    int id,
    int index,
    int sequence,
    String revision,
  ) async => api.readChapterImage(
    db: await _db,
    id: id,
    index: index,
    sequence: sequence,
    revision: revision,
  );

  bool _trimSupported = true;

  @override
  Future<Uint8List?> readTrimmedChapterImage(
    int id,
    int index,
    int sequence,
    String revision,
  ) async {
    if (!_trimSupported) return null;
    try {
      final result = await api.readTrimmedChapterImage(
        db: await _db,
        id: id,
        index: index,
        sequence: sequence,
        revision: revision,
      );
      if (result.isEmpty || result.length > 4 * 1024 * 1024) {
        throw ImageLayoutIssue.invalid;
      }
      return result;
    } catch (error) {
      if (error.toString() !=
          "unknown RPC method 'read_trimmed_chapter_image'") {
        rethrow;
      }
      _trimSupported = false;
      return null;
    }
  }

  @override
  Future<Chapter> read(int id, int chapter) async {
    final value = await api.readChapter(db: await _db, id: id, index: chapter);
    return (title: value.title, text: value.text);
  }

  @override
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final db = await _db;
    final issues = <ChapterHealthIssue>[];
    var start = 0;
    var total = 0;
    var missing = 0;
    var scanned = 0;
    while (cancelled?.call() != true) {
      final page = await api.chapterHealth(db: db, id: id, start: start);
      if (cancelled?.call() == true) break;
      final next = page.nextIndex;
      if (start != 0 &&
          (page.totalChapters != total || page.missingOffline != missing)) {
        throw StateError('Chapter availability changed during the scan.');
      }
      total = page.totalChapters;
      missing = page.missingOffline;
      scanned += page.scannedChapters;
      if (next == null ? scanned != total - missing : next <= start) {
        throw StateError('The chapter scan returned an inconsistent page.');
      }
      for (final issue in page.issues) {
        issues.add(
          ChapterHealthIssue(
            index: issue.index,
            title: issue.title,
            reason: ChapterIssueReason.values.byName(issue.reason.name),
            wordCount: issue.wordCount ?? 0,
            characterCount: issue.characterCount ?? 0,
            replacementCount: issue.replacementCount ?? 0,
            canRepair: issue.canRepair,
            repairToken: issue.repairToken,
          ),
        );
      }
      onProgress?.call(scanned, total - missing);
      if (next == null) break;
      start = next;
    }
    return ChapterHealthReport(
      totalChapters: total,
      scannedChapters: scanned,
      missingOffline: missing,
      issues: List.unmodifiable(issues),
    );
  }

  ReaderPosition _position(wire.ReaderPosition value) => (
    chapter: value.chapter,
    progress: value.progress,
    lastRead: value.lastRead,
    revision: value.revision,
  );

  @override
  Future<ReaderPosition> readerPosition(int id) async =>
      _position(await api.readerPosition(db: await _db, id: id));

  @override
  Future<PositionUpdate> savePosition(
    int id,
    int chapter,
    double progress, {
    required String expectedRevision,
  }) async {
    final update = await api.setPositionChecked(
      db: await _db,
      id: id,
      index: chapter,
      progress: progress,
      expectedRevision: expectedRevision,
    );
    return (saved: update.saved, current: _position(update.current));
  }

  @override
  Future<void> position(int id, int chapter, double progress) async => api
      .setPosition(db: await _db, id: id, index: chapter, progress: progress);

  @override
  Future<void> bookmark(int id, int chapter, bool value) async =>
      api.bookmark(db: await _db, id: id, index: chapter, value: value);

  @override
  Future<void> favorite(int id, bool value) async =>
      api.setFavorite(db: await _db, id: id, value: value);

  @override
  Future<Future<void> Function()> reviewRemoval(int id) async {
    final db = await _db;
    final review = await _removal(() => api.reviewBookRemoval(db: db, id: id));
    return () =>
        _removal(() => api.removeReviewedBook(db: db, id: id, review: review));
  }

  Future<T> _removal<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'bookRemoval.changed' => BookRemovalIssue.changed,
        'collection.limit' => BookRemovalIssue.limit,
        _ => BookRemovalIssue.unavailable,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }

  @override
  Future<void> remove(int id) async => api.removeBook(db: await _db, id: id);

  wire.EpubOptions _epubOptions(EpubExportOptions options) => wire.EpubOptions(
    includeCover: options.includeCover,
    includeToc: options.includeToc,
    numberedChapters: options.numberedChapters,
    relaxedSpacing: options.typography == null && options.relaxedSpacing,
  );

  Future<Uint8List> epubBytes(int id, EpubExportOptions options) async =>
      _exportingEpub(() async => _epubBytes(await _db, id, options));

  Future<Uint8List> _epubBytes(
    String db,
    int id,
    EpubExportOptions options, {
    wire.EpubSelection? selection,
    String? revision,
  }) {
    if ((selection == null) != (revision == null)) throw EpubExportIssue.stale;
    final format = _epubOptions(options);
    if (options.typography case final style?) {
      return api.exportStyledEpub(
        db: db,
        id: id,
        options: format,
        wholeBook: selection == null,
        selection: selection,
        revision: revision,
        typography: wire.EpubTypography(
          family: style.family,
          fontSize: style.fontSize,
          headingPercent: style.headingPercent,
          paragraphSpacing: style.paragraphSpacing,
        ),
      );
    }
    if (selection == null) {
      return api.exportBookWithOptions(db: db, id: id, options: format);
    }
    return api.exportSelectedEpub(
      db: db,
      id: id,
      selection: selection,
      revision: revision!,
      options: format,
    );
  }

  wire.EpubSelection _epubSelection(EpubSelection selection) {
    final indices = selection.indices;
    if (indices.isEmpty ||
        indices.length > 10000 ||
        indices.any((value) => value < 0 || value > 0xffffffff)) {
      throw EpubExportIssue.selection;
    }
    return wire.EpubSelection(
      indices: Uint32List.fromList(indices),
      translated: selection.translated,
      includeImages: selection.includeImages,
    );
  }

  Future<T> _exportingEpub<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on EpubExportIssue {
      rethrow;
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'export.selection' => EpubExportIssue.selection,
        'export.missing' || 'Cannot export a book with unavailable chapters.' =>
          EpubExportIssue.missing,
        'export.imagesRequired' => EpubExportIssue.imagesRequired,
        'export.translation' => EpubExportIssue.translation,
        'export.stale' => EpubExportIssue.stale,
        'EPUB export is too large' || 'transfer.limit' => EpubExportIssue.limit,
        "unknown RPC method 'preview_selected_epub'" ||
        "unknown RPC method 'export_selected_epub'" ||
        "unknown RPC method 'export_styled_epub'" =>
          EpubExportIssue.unsupported,
        _ => EpubExportIssue.failed,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }

  @override
  Future<EpubExportReview> previewSelectedEpub(
    int id,
    EpubSelection selection,
  ) => _exportingEpub(() async {
    final request = _epubSelection(selection);
    final review = await api.previewSelectedEpub(
      db: await _db,
      id: id,
      selection: request,
    );
    if (review.chapters != request.indices.length ||
        review.revision.length != 64 ||
        review.readRevision.length != 64 ||
        request.translated != (review.language?.isNotEmpty == true) ||
        (!request.includeImages && review.images != 0)) {
      throw EpubExportIssue.stale;
    }
    return (
      revision: review.revision,
      readRevision: review.readRevision,
      chapters: review.chapters,
      images: review.images,
      language: review.language,
    );
  });

  @override
  Future<bool> exportSelectedEpub(
    Book book,
    EpubSelection selection,
    EpubExportReview review,
    EpubExportOptions options, {
    required bool Function() current,
  }) => _exportingEpub(() async {
    final request = _epubSelection(selection);
    final db = await _db;
    if (!current()) return false;
    final bytes = await _epubBytes(
      db,
      book.id,
      options,
      selection: request,
      revision: review.revision,
    );
    if (!current()) return false;
    // Keep the suggested name distinct from a full copy of the book.
    final first = request.indices.first + 1;
    final last = request.indices.last + 1;
    final suffix = first == last ? '#$first' : '#$first…$last';
    return _saver.epub('${book.title} ($suffix)', bytes);
  });

  @override
  Future<bool> export(
    Book book, {
    EpubExportOptions options = const EpubExportOptions(),
  }) async => _saver.epub(book.title, await epubBytes(book.id, options));

  @override
  Future<List<Collection>> collections() async => [
    for (final c in await api.categories(db: await _db))
      Collection(c.id, c.name),
  ];

  @override
  Future<Set<int>> members(int category) async =>
      (await api.categoryBooks(db: await _db, category: category)).toSet();

  @override
  Future<int> createCollection(String name, {int? bookId}) async =>
      api.createCategory(db: await _db, name: name, bookId: bookId);
  @override
  Future<Set<int>> bookCollections(int id) async =>
      (await api.categoriesForBook(db: await _db, id: id)).toSet();
  @override
  Future<void> assign(int category, int id, bool value) async => api
      .setMembership(db: await _db, category: category, id: id, value: value);
  @override
  Future<void> deleteCollection(int category) async =>
      api.deleteCategory(db: await _db, category: category);

  @override
  Future<BackupReport?> restore(Future<bool> Function(BackupReport) approve) =>
      restoreWithProgress(approve, (_) {});

  @override
  Future<BackupReport?> restoreWithProgress(
    Future<bool> Function(BackupReport) approve,
    void Function(RestoreProgress progress) report,
  ) async {
    String attempt() => List.generate(
      16,
      (_) => _opdsRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final selection = attempt();
    var stopped = false;
    var finished = false;
    var cancellable = true;
    String? active;
    String? database;

    Future<bool> cancel() async {
      if (finished || stopped || !cancellable) return false;
      stopped = true;
      report((percent: null, cancel: null));
      final id = active;
      final db = database;
      if (id == null || db == null) {
        await cancelBackupSelection(selection);
        return true;
      }
      try {
        final state = await api.restoreBackupStatus(
          db: db,
          operationId: id,
          cancel: true,
        );
        return state < 99;
      } catch (_) {
        // Retry the same opaque cancellation through the next status poll.
        return false;
      }
    }

    Future<wire.RestorePreview> run(String path, String? previewId) async {
      final db = database ??= await _db;
      if (stopped) throw const DocumentReadCancelled();
      final id = active = attempt();
      var polling = false;
      int? shown;
      report((percent: null, cancel: cancel));
      Future<void> poll() async {
        if (polling || active != id || !cancellable) return;
        polling = true;
        try {
          final n = await api.restoreBackupStatus(
            db: db,
            operationId: id,
            cancel: stopped,
          );
          if (active != id || stopped || n <= 0 || n == shown) return;
          shown = n;
          cancellable = n < 99;
          report((percent: n, cancel: cancellable ? cancel : null));
        } catch (_) {
          // Progress is optional. Never replay an interrupted write.
        } finally {
          polling = false;
        }
      }

      final timer = Timer.periodic(
        const Duration(milliseconds: 350),
        (_) => unawaited(poll()),
      );
      try {
        final result = await api.restoreBackupJob(
          db: db,
          path: path,
          operationId: id,
          previewId: previewId,
        );
        if (previewId == null && stopped) throw const DocumentReadCancelled();
        return result;
      } finally {
        active = null;
        timer.cancel();
      }
    }

    report((percent: null, cancel: cancel));
    try {
      return await pickLibraryDocument<BackupReport?>(
        backup: true,
        operationId: selection,
        current: () => !stopped,
        backupProgress: (n) {
          if (!stopped) report((percent: n, cancel: cancel));
        },
        local: (path) {
          if (isPortableBackupName(path)) {
            cancellable = false;
            report((percent: null, cancel: null));
            return restorePath(path, approve);
          }
          return _restore(
            () => run(path, null),
            (id) async => (await run(path, id)).report,
            (plan) async => !stopped && await approve(plan) && !stopped,
          );
        },
        bytes: (name, data) {
          cancellable = false;
          report((percent: null, cancel: null));
          return restoreBytes(name, data, approve);
        },
      );
    } on DocumentReadCancelled {
      return null;
    } catch (error) {
      if (error.toString() == 'restore.cancelled') return null;
      rethrow;
    } finally {
      finished = true;
    }
  }

  // A file path or in-memory upload can change while the dialog is open.
  // Never downgrade to unchecked apply when the server lacks this contract.
  Future<T?> _reviewAndApply<T>(
    Future<({T report, String previewId})> Function() preview,
    Future<T> Function(String previewId) apply,
    Future<bool> Function(T) approve,
  ) async {
    try {
      final plan = await preview();
      if (!await approve(plan.report)) return null;
      return await platformBackupSchedule.duringRestore(
        () => apply(plan.previewId),
      );
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'restore.stale' => RestoreIssue.stale,
        'restore.illustratedUnsupported' => RestoreIssue.illustratedUnsupported,
        'restore.limit' || 'transfer.limit' => RestoreIssue.limit,
        'transfer.storage' || 'profile.storage' => RestoreIssue.storage,
        _ => null,
      };
      if (issue == null) rethrow;
      Error.throwWithStackTrace(issue, stack);
    }
  }

  Future<BackupReport?> _restore(
    Future<wire.RestorePreview> Function() preview,
    Future<wire.RestoreReport> Function(String previewId) apply,
    Future<bool> Function(BackupReport) approve,
  ) => _reviewAndApply<BackupReport>(
    () async {
      final plan = await preview();
      return (report: mapBackupReport(plan.report), previewId: plan.previewId);
    },
    (id) async => mapBackupReport(await apply(id)),
    approve,
  );

  @override
  Future<LegacyRecovery?> recoverIllustratedChapters({
    required RecoverySelection select,
  }) => _recoverChapters(select, illustrated: true);

  @override
  Future<LegacyRecovery?> recoverSelectedText({
    required RecoverySelection select,
    required Future<bool> Function(LegacyRecovery) approveLegacy,
  }) => _recoverChapters(
    select,
    illustrated: false,
    approveLegacy: approveLegacy,
  );

  Future<LegacyRecovery?> _recoverChapters(
    RecoverySelection select, {
    required bool illustrated,
    Future<bool> Function(LegacyRecovery)? approveLegacy,
  }) {
    Future<LegacyRecovery?> review(
      Future<wire.LegacyRecoveryOptions> Function() inspect,
      Future<wire.LegacyRecoveryReview> Function(String, Uint32List) apply,
      Future<wire.LegacyRecoveryReview> Function(String)? applyLegacy,
    ) {
      List<LegacyRecoveryBook>? choices;
      Uint32List? selection;
      return _reviewAndApply<LegacyRecovery>(
        () async {
          final plan = await inspect();
          // A portable backup has no unselected write path, even if a stale
          // client receives a response without book choices.
          if (plan.choices == null && applyLegacy == null) {
            throw RestoreIssue.stale;
          }
          choices = plan.choices
              ?.map<LegacyRecoveryBook>(
                (row) => (
                  slot: row.slot,
                  title: row.title,
                  author: row.author,
                  chapters: row.chapters,
                ),
              )
              .toList(growable: false);
          return (
            report: (books: plan.books, chapters: plan.chapters),
            previewId: plan.previewId,
          );
        },
        (id) async {
          final result = choices == null
              ? await applyLegacy!(id)
              : await apply(id, selection!);
          return (books: result.books, chapters: result.chapters);
        },
        (report) async {
          final books = choices;
          if (books == null) {
            return !illustrated &&
                approveLegacy != null &&
                await approveLegacy(report) &&
                report.books > 0 &&
                report.chapters > 0;
          }
          final slots = await select(report, books);
          if (slots == null || slots.isEmpty) return false;
          // Do not truncate arbitrary Dart integers when crossing the bridge.
          if (slots.length > books.length ||
              slots.any((slot) => slot < 0 || slot >= 10000)) {
            throw RestoreIssue.stale;
          }
          selection = Uint32List.fromList(slots);
          return true;
        },
      );
    }

    return pickLibraryDocument<LegacyRecovery?>(
      backup: true,
      local: (path) {
        final portable = isPortableBackupName(path);
        if (illustrated && !portable) {
          throw const FormatException('restore.invalid');
        }
        final inspect = illustrated
            ? api.recoverPortableIllustratedOptions
            : portable
            ? api.recoverPortableOptions
            : api.recoverLegacyOptions;
        final apply = illustrated
            ? api.recoverPortableIllustratedSelected
            : portable
            ? api.recoverPortableSelected
            : api.recoverLegacySelected;
        return review(
          () async => inspect(db: await _db, path: path),
          (id, slots) async =>
              apply(db: await _db, path: path, previewId: id, slots: slots),
          portable
              ? null
              : (id) async => api.recoverLegacyChecked(
                  db: await _db,
                  path: path,
                  previewId: id,
                ),
        );
      },
      bytes: (name, data) {
        final portable = isPortableBackupName(name);
        if (illustrated && !portable) {
          throw const FormatException('restore.invalid');
        }
        final inspect = illustrated
            ? api.recoverPortableIllustratedOptionsUpload
            : portable
            ? api.recoverPortableOptionsUpload
            : api.recoverLegacyOptionsUpload;
        final apply = illustrated
            ? api.recoverPortableIllustratedSelectedUpload
            : portable
            ? api.recoverPortableSelectedUpload
            : api.recoverLegacySelectedUpload;
        return review(
          () async => inspect(db: await _db, name: name, bytes: data),
          (id, slots) async => apply(
            db: await _db,
            name: name,
            bytes: data,
            previewId: id,
            slots: slots,
          ),
          portable
              ? null
              : (id) async => api.recoverLegacyCheckedUpload(
                  db: await _db,
                  name: name,
                  bytes: data,
                  previewId: id,
                ),
        );
      },
    );
  }

  @override
  Future<LegacyRecovery?> recoverLegacyText(
    Future<bool> Function(LegacyRecovery) approve,
  ) => pickLibraryDocument<LegacyRecovery?>(
    backup: true,
    local: (path) => recoverLegacyPath(path, approve),
    bytes: (name, data) => recoverLegacyBytes(name, data, approve),
  );

  Future<LegacyRecovery?> recoverLegacyPath(
    String path,
    Future<bool> Function(LegacyRecovery) approve,
  ) => _recover(
    () async => api.recoverLegacyPreview(db: await _db, path: path),
    (id) async =>
        api.recoverLegacyChecked(db: await _db, path: path, previewId: id),
    approve,
  );

  Future<LegacyRecovery?> recoverLegacyBytes(
    String name,
    List<int> bytes,
    Future<bool> Function(LegacyRecovery) approve,
  ) => _recover(
    () async =>
        api.recoverLegacyPreviewUpload(db: await _db, name: name, bytes: bytes),
    (id) async => api.recoverLegacyCheckedUpload(
      db: await _db,
      name: name,
      bytes: bytes,
      previewId: id,
    ),
    approve,
  );

  Future<LegacyRecovery?> _recover(
    Future<wire.LegacyRecoveryReview> Function() preview,
    Future<wire.LegacyRecoveryReview> Function(String previewId) apply,
    Future<bool> Function(LegacyRecovery) approve,
  ) {
    LegacyRecovery counts(wire.LegacyRecoveryReview data) =>
        (books: data.books, chapters: data.chapters);
    return _reviewAndApply<LegacyRecovery>(
      () async {
        final plan = await preview();
        return (report: counts(plan), previewId: plan.previewId);
      },
      (id) async => counts(await apply(id)),
      (report) async =>
          await approve(report) && report.books > 0 && report.chapters > 0,
    );
  }

  Future<BackupReport?> restorePath(
    String path,
    Future<bool> Function(BackupReport) approve,
  ) => _restore(
    () async => api.restoreBackupPreview(db: await _db, path: path),
    (id) async =>
        api.restoreBackupChecked(db: await _db, path: path, previewId: id),
    approve,
  );

  @override
  Future<BackupReport?> restoreBytes(
    String name,
    List<int> bytes,
    Future<bool> Function(BackupReport) approve,
  ) => _restore(
    () async =>
        api.restoreBackupPreviewUpload(db: await _db, name: name, bytes: bytes),
    (id) async => api.restoreBackupCheckedUpload(
      db: await _db,
      name: name,
      bytes: bytes,
      previewId: id,
    ),
    approve,
  );

  @override
  Future<Uint8List> backupBytes() async => api.backupLibrary(db: await _db);

  @override
  Future<String?> backupToFolder({
    required String directory,
    required String name,
    required bool stageForAndroid,
    bool Function()? stillApproved,
  }) async {
    final db = await _db;
    if (stillApproved?.call() == false) throw StateError('Backup cancelled.');
    return api.backupLibraryToFolder(
      db: db,
      directory: directory,
      name: name,
      stageForAndroid: stageForAndroid,
    );
  }

  @override
  Future<bool> backup({bool Function()? stillApproved}) async {
    if (stillApproved?.call() == false) return false;
    final bytes = await backupBytes();
    if (stillApproved?.call() == false) return false;
    return _saver.backup(bytes);
  }

  @override
  Future<bool> backupCustom(
    Set<BackupSection> sections,
    bool Function() stillApproved,
  ) async {
    final db = await _db;
    if (!stillApproved()) return false;
    final bytes = await api.backupLibraryCustom(
      db: db,
      covers: sections.contains(BackupSection.covers),
      annotations: sections.contains(BackupSection.annotations),
      translations: sections.contains(BackupSection.translations),
      reviews: sections.contains(BackupSection.reviews),
      quotes: sections.contains(BackupSection.quotes),
      readingRules: sections.contains(BackupSection.readingRules),
      statistics: sections.contains(BackupSection.statistics),
      categories: sections.contains(BackupSection.categories),
      downloads: sections.contains(BackupSection.downloads),
      cloud: sections.contains(BackupSection.cloud),
    );
    if (!stillApproved()) return false;
    return _saver.backup(bytes);
  }
}
