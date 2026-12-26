part of 'native_library.dart';

mixin _NativeNotebook
    implements
        Notebook,
        NotebookIndex,
        NotebookExporter,
        ChapterHighlightReader {
  Future<String> get _db;
  DocumentSaver get _saver;

  @override
  Future<bool> exportNotebook(
    int bookId, {
    required bool markdown,
    required bool bookmarks,
    required String query,
    int? index,
    int? color,
    bool notesOnly = false,
    required bool Function() current,
  }) async {
    if (!current()) return false;
    try {
      final db = await _db;
      if (!current()) return false;
      final bytes = await api.exportNotebook(
        db: db,
        bookId: bookId,
        query: query,
        index: bookmarks ? null : index,
        color: bookmarks ? null : color,
        notesOnly: !bookmarks && notesOnly,
        bookmarks: bookmarks,
        markdown: markdown,
      );
      if (!current()) return false;
      return await _saver.notebook(bytes, markdown: markdown);
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'notebook.empty' => NotebookExportIssue.empty,
        'notebook.limit' => NotebookExportIssue.limit,
        'notebook.changed' => NotebookExportIssue.changed,
        'notebook.unsupported' => NotebookExportIssue.unsupported,
        _ => NotebookExportIssue.failed,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }

  Note _note(wire.ReaderAnnotation row) => (
    id: row.id,
    bookId: row.bookId,
    index: row.index,
    start: row.startUtf16,
    end: row.endUtf16,
    quote: row.quote,
    note: row.note,
    color: row.color,
    revision: row.revision,
    updatedAt: row.updatedAt,
    status: row.status,
  );

  @override
  Future<Note> annotate(
    int bookId,
    int index,
    int start,
    int end,
    String quote,
    String note,
    int color,
  ) async => _note(
    await api.createAnnotation(
      db: await _db,
      draft: wire.AnnotationDraft(
        bookId: bookId,
        index: index,
        startUtf16: start,
        endUtf16: end,
        quote: quote,
        note: note,
        color: color,
      ),
    ),
  );

  @override
  Future<Note> editNote(Note prior, String note, int color) async => _note(
    await api.editAnnotation(
      db: await _db,
      id: prior.id,
      revision: prior.revision,
      note: note,
      color: color,
    ),
  );

  @override
  Future<void> deleteNote(Note prior) async => api.deleteAnnotation(
    db: await _db,
    id: prior.id,
    revision: prior.revision,
  );

  @override
  Future<List<HighlightAnchor>> chapterHighlights(
    int bookId,
    int index, {
    required int offset,
    required int limit,
  }) async => [
    for (final item in await api.chapterHighlights(
      db: await _db,
      bookId: bookId,
      index: index,
      offset: offset,
      limit: limit,
    ))
      (
        id: item.id,
        start: item.startUtf16,
        end: item.endUtf16,
        color: item.color,
        updatedAt: item.updatedAt,
        quote: item.quote,
      ),
  ];

  @override
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  }) async => [
    for (final row in await api.listAnnotations(
      db: await _db,
      bookId: bookId,
      index: index,
      offset: offset,
      limit: limit,
    ))
      _note(row),
  ];

  @override
  Future<List<Note>> findNotes(
    int bookId, {
    required String query,
    int? index,
    int? color,
    bool notesOnly = false,
    int offset = 0,
    int limit = 50,
  }) async {
    if (query.trim().isEmpty && color == null && !notesOnly) {
      return notes(bookId, index: index, offset: offset, limit: limit);
    }
    try {
      final rows = await api.findAnnotations(
        db: await _db,
        bookId: bookId,
        index: index,
        query: query,
        color: color,
        notesOnly: notesOnly,
        offset: offset,
        limit: limit,
      );
      return [for (final row in rows) _note(row)];
    } catch (error, stack) {
      if (error.toString() == 'notebook.upgrade') {
        Error.throwWithStackTrace(NotebookIndexIssue.upgrade, stack);
      }
      rethrow;
    }
  }

  @override
  Future<List<NotebookBookmark>> findBookmarks(
    int bookId, {
    required String query,
    int offset = 0,
    int limit = 50,
  }) async {
    try {
      final page = await api.chapterPage(
        db: await _db,
        query: wire.ChapterQuery(
          bookId: bookId,
          order: wire.ChapterOrder.source,
          descending: false,
          search: query.trim().isEmpty ? null : query,
          filters: [
            wire.ChapterConstraint(
              filter: wire.ChapterFilter.bookmarked,
              include: true,
            ),
          ],
          offset: offset,
          limit: limit,
        ),
      );
      return [
        for (final entry in page.items)
          (
            index: entry.index,
            title: entry.title,
            available: entry.available,
            wasRead: entry.wasRead,
          ),
      ];
    } catch (error, stack) {
      if (error.toString() == 'notebook.upgrade') {
        Error.throwWithStackTrace(NotebookIndexIssue.upgrade, stack);
      }
      rethrow;
    }
  }

  @override
  Future<TextResults> searchText(
    int bookId,
    String query, {
    int? index,
    SearchCursor? from,
    int limit = 50,
  }) async {
    final page = await api.searchBook(
      db: await _db,
      bookId: bookId,
      index: index,
      query: query,
      fromIndex: from?.chapter ?? (index ?? 0),
      fromUtf16: from?.offset ?? 0,
      limit: limit,
    );
    return textResults(page);
  }

  @override
  Future<int> changeChapters(
    int bookId,
    List<int> indices, {
    bool? read,
    bool? bookmarked,
  }) async => api.batchChapters(
    db: await _db,
    bookId: bookId,
    indices: indices,
    read: read,
    bookmarked: bookmarked,
  );
}
