part of 'native_library.dart';

mixin _NativeSources
    implements
        MigrationRepository,
        MigrationCandidateRepository,
        LinkedChapterReader,
        BookLinkReader {
  Future<String> get _db;
  Book _book(wire.BookSummary row);

  @override
  Future<MigrationCandidates> migrationCandidates({
    String? sourceId,
    required int after,
    required String query,
  }) async {
    final result = await api.migrationCandidates(
      db: await _db,
      sourceId: sourceId,
      after: after,
      query: query,
    );
    return (
      groups: [
        for (final group in result.groups)
          (sourceId: group.sourceId, count: group.count),
      ],
      ids: List<int>.unmodifiable(result.ids),
      more: result.more,
    );
  }

  wire.LinkedDetails _details(String sourceId, BookDetails details) =>
      wire.LinkedDetails(
        sourceId: sourceId,
        bookUrl: details.book.url.toString(),
        title: details.book.title,
        author: details.book.author,
        synopsis: details.summary,
        genres: details.genres,
        publicationStatus: details.publicationStatus,
        chapters: [
          for (final chapter in details.chapters)
            wire.LinkedChapter(
              title: chapter.title,
              uploadedAtMs: chapter.uploadedAtMs,
              url: chapter.url.toString(),
            ),
        ],
      );

  Future<Book?> addSource(String sourceId, BookDetails details) async {
    try {
      final row = await api.addSourceBook(
        db: await _db,
        details: _details(sourceId, details),
      );
      return row == null ? null : _book(row);
    } catch (error, stack) {
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.unavailable,
          operation: SourceOperation.catalog,
          cause: error,
        ),
        stack,
      );
    }
  }

  Future<Book> linkSource(String sourceId, BookDetails details) async => _book(
    await api.linkSourceBook(
      db: await _db,
      details: _details(sourceId, details),
    ),
  );

  Future<CatalogLink?> linkedCatalog(
    String sourceId,
    Uri bookUrl, {
    Uri? chapterUrl,
  }) async {
    try {
      final result = await api.linkedCatalog(
        db: await _db,
        sourceId: sourceId,
        bookUrl: bookUrl.toString(),
        chapterUrl: chapterUrl?.toString(),
      );
      return result == null
          ? null
          : (
              book: _book(result.book),
              revision: result.revision,
              read: result.read,
              ordinal: result.ordinal,
            );
    } catch (error, stack) {
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.catalogLibrary,
          operation: SourceOperation.catalog,
          cause: error,
        ),
        stack,
      );
    }
  }

  @override
  Future<LinkedSelection?> linkedChapterWindow(
    int bookId,
    List<int> ordinals,
  ) async {
    final window = await api.linkedChapterWindow(
      db: await _db,
      bookId: bookId,
      ordinals: ordinals,
    );
    if (window == null) return null;
    final wanted = ordinals.toSet();
    if (window.chapters.length != window.ordinals.length ||
        window.ordinals.any((ordinal) => !wanted.remove(ordinal))) {
      throw const SourceFailure(SourceIssue.changed);
    }
    return (
      sourceId: window.sourceId,
      revision: window.revision,
      byIndex: Map<int, RemoteChapter>.unmodifiable({
        for (final (i, chapter) in window.chapters.indexed)
          window.ordinals[i]: _remoteChapter(chapter),
      }),
    );
  }

  RemoteChapter _remoteChapter(wire.LinkedChapter chapter) => (
    title: chapter.title,
    url: Uri.parse(chapter.url),
    uploadedAtMs: chapter.uploadedAtMs?.toInt(),
  );

  Future<LinkedBook?> linkedBook(int id) async {
    final state = await api.linkedState(db: await _db, bookId: id);
    if (state == null) return null;
    final saved = state.details;
    return LinkedBook(
      sourceId: saved.sourceId,
      revision: state.revision,
      ordinals: state.ordinals,
      details: (
        book: (
          title: saved.title,
          author: saved.author,
          url: Uri.parse(saved.bookUrl),
        ),
        summary: saved.synopsis,
        genres: saved.genres,
        publicationStatus: saved.publicationStatus,
        chapters: List<RemoteChapter>.unmodifiable(
          saved.chapters.map(_remoteChapter),
        ),
      ),
    );
  }

  Future<List<int>> linkedIds() async => api.linkedIds(db: await _db);

  RefreshTarget _refreshTarget(wire.RefreshTarget item) => (
    bookId: item.bookId,
    revision: item.revision,
    sourceId: item.sourceId,
    book: (
      title: item.title,
      author: item.author,
      url: Uri.parse(item.bookUrl),
    ),
  );

  Future<List<RefreshTarget>> refreshTargets(List<int> bookIds) async => [
    for (final item in await api.refreshTargets(
      db: await _db,
      bookIds: bookIds,
    ))
      _refreshTarget(item),
  ];

  Future<List<RefreshTarget>> bulkRefreshTargets(List<int> bookIds) async => [
    for (final item in await api.bulkRefreshTargets(
      db: await _db,
      bookIds: bookIds,
    ))
      _refreshTarget(item),
  ];

  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  ) async => api.storeLinkedDownload(
    db: await _db,
    bookId: id,
    revision: revision,
    index: index,
    url: url.toString(),
    text: text,
  );

  Future<int> evictLinked(int id, int revision, List<Uri> urls) async =>
      api.evictLinkedChapters(
        db: await _db,
        bookId: id,
        revision: revision,
        urls: [for (final url in urls) url.toString()],
      );

  Future<RefreshResult> refreshAndDownload(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  ) async {
    final result = await api.refreshAndDownload(
      db: await _db,
      bookId: id,
      revision: revision,
      details: _details(sourceId, details),
    );
    return (book: _book(result.book), added: result.added);
  }

  Future<RefreshResult> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  ) async {
    final result = await api.refreshLinkedBookCounted(
      db: await _db,
      bookId: id,
      revision: revision,
      details: _details(sourceId, details),
    );
    return (book: _book(result.book), added: result.added);
  }

  Future<Book> saveCover(
    int id,
    int revision,
    Uri url,
    Uint8List bytes,
  ) async => _book(
    await api.saveLinkedCover(
      db: await _db,
      bookId: id,
      revision: revision,
      url: url.toString(),
      bytes: bytes,
    ),
  );

  @override
  Future<MigrationOrigin?> migrationOrigin(int bookId) async {
    return _origin(await api.migrationOrigin(db: await _db, bookId: bookId));
  }

  @override
  Future<BookLinkReview> readBookLinks(int bookId) async {
    final links = await api.bookLinks(db: await _db, bookId: bookId);
    final saved = links.active;
    if (links.origin?.sourceId != saved?.sourceId ||
        links.origin?.bookUrl != saved?.bookUrl) {
      // A provider switch may have separated the older server's two reads.
      throw const SourceFailure(SourceIssue.changed);
    }
    return (
      origin: _origin(links.origin),
      active: saved == null
          ? null
          : ActiveBookLink(
              sourceId: saved.sourceId,
              revision: saved.revision,
              book: (
                url: Uri.parse(saved.bookUrl),
                title: saved.title,
                author: saved.author,
              ),
              summary: saved.synopsis,
              genres: saved.genres,
              publicationStatus: saved.publicationStatus,
              ordinals: saved.ordinals,
            ),
    );
  }

  MigrationOrigin? _origin(wire.MigrationOrigin? info) {
    if (info == null) return null;
    return (
      sourceId: info.sourceId,
      bookUrl: info.bookUrl,
      legacySourceId: info.legacySourceId,
      legacyBookKey: info.legacyBookKey,
      canUndo: info.canUndo,
    );
  }

  wire.MigrationDraft _draft(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
  ) => wire.MigrationDraft(
    bookId: bookId,
    target: _details(sourceId, details),
    choices: [
      for (final entry in choices.entries)
        wire.MigrationChoice(index: entry.key, targetIndex: entry.value),
    ],
  );

  @override
  Future<MigrationPlan> previewMove(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
  ) async {
    final report = await api.previewMigration(
      db: await _db,
      draft: _draft(bookId, sourceId, details, choices),
    );
    return (
      token: report.token,
      matched: report.matched,
      unmatched: report.unmatched,
      append: report.append,
      rows: [
        for (final row in report.rows)
          (
            index: row.index,
            title: row.title,
            available: row.available,
            bookmarked: row.bookmarked,
            wasRead: row.wasRead,
            notes: row.notes,
            targetIndex: row.targetIndex,
            reason: row.reason,
          ),
      ],
    );
  }

  @override
  Future<Book> applyMove(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
    String token,
  ) async => _book(
    await api.applyMigration(
      db: await _db,
      draft: _draft(bookId, sourceId, details, choices),
      token: token,
    ),
  );

  @override
  Future<Book> undoMove(int bookId, int revision) async => _book(
    await api.undoMigration(db: await _db, bookId: bookId, revision: revision),
  );
}
