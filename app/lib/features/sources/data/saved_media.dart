part of 'wasm_backend_native.dart';

mixin _SavedMedia on _SourceRequests
    implements SavedMediaStore, SavedMediaArtwork, MediaHistoryStore {
  int get _accessGeneration;

  void _savedSession(int session, [bool Function()? approved]) {
    if (session != _accessGeneration || approved?.call() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
  }

  @override
  Future<MediaVisitPage> mediaVisits({
    required String search,
    required int limit,
    String? before,
    bool latest = false,
  }) async {
    final session = _accessGeneration;
    try {
      await ensureEngine();
      final db = await EngineDatabase().path;
      _savedSession(session);
      final page = await api.wasmMediaVisits(
        db: db,
        search: search,
        before: before,
        limit: limit,
        latest: latest,
      );
      _savedSession(session);
      return (
        items: List<MediaVisit>.unmodifiable([
          for (final row in page.items)
            (
              token: row.token,
              sourceId: row.sourceId,
              title: row.title,
              kind: row.kind,
              positionTitle: row.positionTitle,
              progress: row.progress,
              artwork: row.artwork,
            ),
        ]),
        hasMore: page.hasMore,
      );
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.load, error, stack);
    }
  }

  @override
  Future<MediaVisitTarget> mediaVisitTarget(
    Source source,
    MediaVisit visit, {
    required bool Function() current,
    List<String> episodeKeys = const [],
  }) async {
    final session = _accessGeneration;
    try {
      if (source.adult ||
          source.id != visit.sourceId ||
          source.sha256.isEmpty) {
        throw const SourceFailure(SourceIssue.changed);
      }
      final dir = await _dir();
      final db = await EngineDatabase().path;
      _savedSession(session, current);
      final row = await api.wasmMediaVisitTarget(
        db: db,
        dir: dir,
        selection: wasmSelection(source),
        token: visit.token,
        episodeKeys: episodeKeys,
      );
      _savedSession(session, current);
      final chapter = row.chapterUrl;
      return (
        book: sourceUrl(row.bookUrl, origin: source.base),
        chapter: chapter == null
            ? null
            : sourceUrl(chapter, origin: source.base),
        video: row.video,
        savedId: row.savedId,
        episodeIndex: row.episodeIndex,
      );
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  @override
  Future<void> removeMediaVisit(
    MediaVisit visit, {
    required bool Function() approved,
  }) async {
    final session = _accessGeneration;
    try {
      await ensureEngine();
      final db = await EngineDatabase().path;
      _savedSession(session, approved);
      await api.wasmMediaVisitRemove(db: db, token: visit.token, consent: true);
      _savedSession(session);
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.load, error, stack);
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
      return mapSavedMedia(row);
    } on SourceFailure {
      rethrow;
    } catch (error, stack) {
      _fail(SourceOperation.catalog, error, stack);
    }
  }

  @override
  Future<void> cacheSavedMediaArtwork(
    Source source,
    SavedMedia row,
    Uri image, {
    required bool Function() approved,
  }) async {
    if (source.adult ||
        source.sha256.isEmpty ||
        row.sourceId != source.id ||
        !approved()) {
      return;
    }
    final book = row.url;
    final session = _accessGeneration;
    try {
      if (sourceUrl(book.toString(), origin: source.base) != book ||
          sourceCover(source, image.toString()) != image) {
        return;
      }
      final dir = await _dir();
      final db = await EngineDatabase().path;
      _savedSession(session, approved);
      await api.wasmSavedMediaCacheArtwork(
        db: db,
        dir: dir,
        selection: wasmSelection(source),
        bookUrl: book.toString(),
        savedId: row.id,
        imageUrl: image.toString(),
      );
      _savedSession(session);
    } on FormatException {
      // Stale image candidates do not change the saved work.
      return;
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
        items: List<SavedMedia>.unmodifiable(page.items.map(mapSavedMedia)),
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
