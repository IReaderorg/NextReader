part of 'native_library.dart';

mixin _NativeNotebook implements Notebook {
  Future<String> get _db;

  Note _note(annotations.ReaderAnnotation row) => (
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
      draft: annotations.AnnotationDraft(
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
    return (
      hits: [
        for (final hit in page.hits)
          (
            index: hit.index,
            title: hit.title,
            start: hit.startUtf16,
            end: hit.endUtf16,
            excerpt: hit.excerpt,
          ),
      ],
      next: page.nextIndex == null
          ? null
          : (chapter: page.nextIndex!, offset: page.nextUtf16),
    );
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
