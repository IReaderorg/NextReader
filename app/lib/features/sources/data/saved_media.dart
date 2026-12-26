part of 'wasm_backend_native.dart';

mixin _SavedMedia on _SourceRequests implements SavedMediaStore {
  int get _accessGeneration;

  SavedMedia _savedItem(wire.WasmSavedMedia row) => (
    id: row.id,
    sourceId: row.sourceId,
    url: Uri.parse(row.bookUrl),
    title: row.title,
    kind: row.kind,
    hasPosition: row.positionRevision > 0,
    positionRevision: row.positionRevision,
  );

  void _savedSession(int session, [bool Function()? approved]) {
    if (session != _accessGeneration || approved?.call() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
  }

  @override
  Future<SavedMediaReview?> reviewMedia(Source source, Uri book) async {
    if (source.adult || !source.mayHaveContent) return null;
    final session = _accessGeneration;
    try {
      final dir = await _dir();
      final db = await EngineDatabase().path;
      _savedSession(session);
      final row = await api.wasmSavedMediaReview(
        db: db,
        dir: dir,
        selection: wasmSelection(source),
        bookUrl: book.toString(),
      );
      _savedSession(session);
      return row == null
          ? null
          : (
              token: row.token,
              title: row.title,
              kind: row.kind,
              savedId: row.savedId,
            );
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  @override
  Future<SavedMedia> saveMedia(
    Source source,
    Uri book,
    SavedMediaReview review, {
    required bool Function() approved,
  }) async {
    final session = _accessGeneration;
    try {
      final dir = await _dir();
      final db = await EngineDatabase().path;
      _savedSession(session, approved);
      final row = await api.wasmSavedMediaAdd(
        db: db,
        dir: dir,
        selection: wasmSelection(source),
        bookUrl: book.toString(),
        reviewed: wire.WasmSavedMediaReview(
          title: review.title,
          kind: review.kind,
          savedId: review.savedId,
          token: review.token,
        ),
        consent: true,
      );
      _savedSession(session);
      return _savedItem(row);
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  @override
  Future<SavedMediaPage> savedMedia({
    required String query,
    int? before,
  }) async {
    final session = _accessGeneration;
    try {
      await ensureEngine();
      final db = await EngineDatabase().path;
      _savedSession(session);
      final page = await api.wasmSavedMediaPage(
        db: db,
        query: query,
        before: before,
      );
      _savedSession(session);
      return (
        items: List<SavedMedia>.unmodifiable(page.items.map(_savedItem)),
        hasMore: page.hasMore,
      );
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.load, error, stack);
    }
  }

  @override
  Future<void> removeMedia(
    SavedMedia item, {
    required bool Function() approved,
  }) async {
    final session = _accessGeneration;
    try {
      await ensureEngine();
      final db = await EngineDatabase().path;
      _savedSession(session, approved);
      await api.wasmSavedMediaRemove(
        db: db,
        item: wire.WasmSavedMedia(
          id: item.id,
          sourceId: item.sourceId,
          bookUrl: item.url.toString(),
          title: item.title,
          kind: item.kind,
          positionRevision: item.positionRevision,
        ),
        consent: true,
      );
      _savedSession(session);
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.load, error, stack);
    }
  }
}
