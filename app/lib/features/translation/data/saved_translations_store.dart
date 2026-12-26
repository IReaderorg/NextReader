import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/text_results.dart';
import '../../library/domain/notebook.dart' show SearchCursor, TextResults;
import '../../../bridge/wire.dart' as wire;
import '../domain/saved_translation.dart';

SavedTranslationRepository createSavedTranslationRepository() => useTestStores
    ? MemorySavedTranslationRepository()
    : EngineSavedTranslationRepository();

/// Native and web use the same library database and chapter matching policy.
final class EngineSavedTranslationRepository
    implements
        SavedTranslationRepository,
        SavedTranslationIndex,
        SavedTextSearch {
  EngineSavedTranslationRepository({String? database})
    : _location = EngineDatabase(database);
  final EngineDatabase _location;
  Future<String> get _db => _location.path;

  @override
  Future<SavedTranslation?> load(
    int bookId,
    int chapterIndex, {
    bool matching = true,
  }) async {
    final entry = await api.translationGet(
      db: await _db,
      bookId: bookId,
      chapterIndex: chapterIndex,
      matching: matching,
    );
    return entry == null ? null : _saved(entry);
  }

  SavedTranslation _saved(wire.TranslationRecord entry) => SavedTranslation(
    bookId: entry.bookId,
    chapterIndex: entry.chapterIndex,
    title: entry.title,
    sourceLang: entry.sourceLang,
    targetLang: entry.targetLang,
    sourceHash: entry.sourceHash,
    text: entry.text,
    updatedAtMs: entry.updatedAtMs,
  );

  @override
  Future<SavedTranslationView?> openSavedView(int bookId, int chapterIndex) =>
      _indexed((db) async {
        final view = await api.translationReadView(
          db: db,
          bookId: bookId,
          chapterIndex: chapterIndex,
        );
        if (view == null) return null;
        final row = view.entry;
        if (row.bookId != bookId ||
            row.chapterIndex != chapterIndex ||
            view.revision.length != 64) {
          throw SavedTranslationIndexIssue.changed;
        }
        return (entry: _saved(row), revision: view.revision);
      });

  @override
  Future<TextResults> findSavedText(
    SavedTranslationView view,
    String query,
    SearchCursor? from,
    int limit,
  ) => _indexed((db) async {
    final entry = view.entry;
    if (from != null &&
        (from.chapter != entry.chapterIndex ||
            from.offset < 0 ||
            from.offset > entry.text.length)) {
      throw SavedTranslationIndexIssue.changed;
    }
    final page = await api.translationFindText(
      db: db,
      bookId: entry.bookId,
      chapterIndex: entry.chapterIndex,
      revision: view.revision,
      query: query,
      fromUtf16: from?.offset ?? 0,
      limit: limit,
    );
    return textResults(page);
  });

  @override
  Future<void> save(
    SavedTranslation translation, {
    required String original,
  }) async => api.translationSave(
    db: await _db,
    entry: wire.TranslationRecord(
      bookId: translation.bookId,
      chapterIndex: translation.chapterIndex,
      title: translation.title,
      sourceLang: translation.sourceLang,
      targetLang: translation.targetLang,
      sourceHash: '',
      text: translation.text,
      updatedAtMs: translation.updatedAtMs,
    ),
    original: original,
  );

  List<SavedTranslationSummary> _summaries(
    List<wire.TranslationSummary> entries,
  ) => [
    for (final entry in entries)
      SavedTranslationSummary(
        bookId: entry.bookId,
        chapterIndex: entry.chapterIndex,
        title: entry.title,
        sourceLang: entry.sourceLang,
        targetLang: entry.targetLang,
        updatedAtMs: entry.updatedAtMs,
        charCount: entry.charCount,
      ),
  ];

  wire.TranslationSummary _expected(SavedTranslationSummary entry) =>
      wire.TranslationSummary(
        bookId: entry.bookId,
        chapterIndex: entry.chapterIndex,
        title: entry.title,
        sourceLang: entry.sourceLang,
        targetLang: entry.targetLang,
        updatedAtMs: entry.updatedAtMs,
        charCount: entry.charCount,
      );

  Future<T> _indexed<T>(Future<T> Function(String db) call) async {
    try {
      return await call(await _db);
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'translation.changed' => SavedTranslationIndexIssue.changed,
        'translation.upgrade' => SavedTranslationIndexIssue.upgrade,
        _ => null,
      };
      if (issue == null) rethrow;
      Error.throwWithStackTrace(issue, stack);
    }
  }

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async =>
      _summaries(await api.translationList(db: await _db, bookId: bookId));

  @override
  Future<List<SavedTranslationSummary>> searchSaved({
    int? bookId,
    required String query,
    int? chapterNumber,
    int offset = 0,
    int limit = 50,
  }) async => _summaries(
    await _indexed(
      (db) => api.translationSearchPage(
        db: db,
        bookId: bookId,
        query: query,
        chapterNumber: chapterNumber,
        offset: offset,
        limit: limit,
        inspectStored: false,
      ),
    ),
  );

  @override
  Future<String> reviewDelete(SavedTranslationSummary expected) => _indexed(
    (db) => api.translationReviewDelete(db: db, expected: _expected(expected)),
  );

  @override
  Future<void> deleteReviewed(
    SavedTranslationSummary expected,
    String previewId,
  ) => _indexed(
    (db) => api.translationDeleteReviewed(
      db: db,
      expected: _expected(expected),
      previewId: previewId,
    ),
  );

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) async =>
      api.translationDelete(
        db: await _db,
        bookId: bookId,
        chapterIndex: chapterIndex,
      );
}

/// Preview and test fixture. Production always uses the library engine.
class MemorySavedTranslationRepository implements SavedTranslationRepository {
  final _store = <(int, int), SavedTranslation>{};

  @override
  Future<SavedTranslation?> load(
    int bookId,
    int chapterIndex, {
    bool matching = true,
  }) async => _store[(bookId, chapterIndex)];

  @override
  Future<void> save(
    SavedTranslation translation, {
    required String original,
  }) async {
    _store[(translation.bookId, translation.chapterIndex)] = translation;
  }

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    final items = [
      for (final entry in _store.values)
        if (bookId == null || entry.bookId == bookId)
          SavedTranslationSummary(
            bookId: entry.bookId,
            chapterIndex: entry.chapterIndex,
            title: entry.title,
            sourceLang: entry.sourceLang,
            targetLang: entry.targetLang,
            updatedAtMs: entry.updatedAtMs,
            charCount: entry.text.length,
          ),
    ];
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) async {
    if (chapterIndex != null) {
      _store.remove((bookId, chapterIndex));
    } else {
      _store.removeWhere((key, _) => key.$1 == bookId);
    }
  }
}
