import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/reviews.dart';

ReviewStore createReviewStore() =>
    useTestStores ? MemoryReviewStore() : EngineReviewStore();

/// SQLite reviews share their book and chapter identities with the library.
final class EngineReviewStore implements ReviewStore, ReviewedEdits {
  EngineReviewStore({String? database}) : _location = EngineDatabase(database);
  final EngineDatabase _location;
  Future<String> get _db => _location.path;

  @override
  Future<BookReview?> getBookReview(int bookId) async {
    final entry = await api.reviewGet(db: await _db, bookId: bookId);
    if (entry == null) return null;
    return BookReview(
      bookId: entry.bookId,
      rating: entry.rating,
      headline: entry.title,
      body: entry.body,
      spoiler: entry.spoiler,
      storedTimeUs: entry.updatedAtUs,
      updatedAt: DateTime.fromMicrosecondsSinceEpoch(
        entry.updatedAtUs,
        isUtc: true,
      ),
    );
  }

  wire.ReviewRecord _bookRecord(BookReview review) => wire.ReviewRecord(
    bookId: review.bookId,
    chapterIndex: null,
    rating: review.rating,
    title: review.headline,
    body: review.body,
    spoiler: review.spoiler,
    updatedAtUs: review.versionTimeUs,
  );

  Future<void> _change(
    wire.ReviewRecord? expected,
    wire.ReviewRecord? replacement,
  ) async {
    try {
      await api.reviewChange(
        db: await _db,
        expected: expected,
        replacement: replacement,
      );
    } catch (error, stack) {
      final issue = switch (error.toString()) {
        'review.changed' => ReviewEditIssue.changed,
        'review.upgrade' => ReviewEditIssue.upgrade,
        _ => null,
      };
      if (issue == null) rethrow;
      Error.throwWithStackTrace(issue, stack);
    }
  }

  @override
  Future<void> changeBookReview(
    BookReview? expected,
    BookReview? replacement,
  ) => _change(
    expected == null ? null : _bookRecord(expected),
    replacement == null ? null : _bookRecord(replacement),
  );

  @override
  Future<void> saveBookReview(BookReview review) async =>
      api.reviewSave(db: await _db, entry: _bookRecord(review));

  @override
  Future<void> deleteBookReview(int bookId) async =>
      api.reviewDelete(db: await _db, bookId: bookId);

  @override
  Future<int> chapterReviewCount(int bookId) async =>
      api.chapterReviewCount(db: await _db, bookId: bookId);

  ChapterReview _chapter(wire.ReviewRecord entry) => ChapterReview(
    bookId: entry.bookId,
    chapterIndex: entry.chapterIndex!,
    chapterTitle: entry.title,
    rating: entry.rating,
    note: entry.body,
    storedTimeUs: entry.updatedAtUs,
    updatedAt: DateTime.fromMicrosecondsSinceEpoch(
      entry.updatedAtUs,
      isUtc: true,
    ),
  );

  @override
  Future<List<ChapterReview>> chapterReviews(int bookId) async {
    final entries = await api.chapterReviews(db: await _db, bookId: bookId);
    return [for (final entry in entries) _chapter(entry)];
  }

  @override
  Future<ChapterReview?> getChapterReview(int bookId, int chapterIndex) async {
    final entry = await api.reviewGet(
      db: await _db,
      bookId: bookId,
      chapterIndex: chapterIndex,
    );
    return entry == null ? null : _chapter(entry);
  }

  wire.ReviewRecord _chapterRecord(ChapterReview review) => wire.ReviewRecord(
    bookId: review.bookId,
    chapterIndex: review.chapterIndex,
    rating: review.rating,
    title: review.chapterTitle,
    body: review.note,
    spoiler: false,
    updatedAtUs: review.versionTimeUs,
  );

  @override
  Future<void> changeChapterReview(
    ChapterReview? expected,
    ChapterReview? replacement,
  ) => _change(
    expected == null ? null : _chapterRecord(expected),
    replacement == null ? null : _chapterRecord(replacement),
  );

  @override
  Future<void> saveChapterReview(ChapterReview review) async =>
      api.reviewSave(db: await _db, entry: _chapterRecord(review));

  @override
  Future<void> deleteChapterReview(int bookId, int chapterIndex) async => api
      .reviewDelete(db: await _db, bookId: bookId, chapterIndex: chapterIndex);
}

/// Isolated fixtures for previews and widget tests.
class MemoryReviewStore implements ReviewStore {
  final _books = <int, BookReview>{};
  final _chapters = <(int, int), ChapterReview>{};

  @override
  Future<BookReview?> getBookReview(int bookId) async {
    return _books[bookId];
  }

  @override
  Future<int> chapterReviewCount(int bookId) async =>
      _chapters.keys.where((key) => key.$1 == bookId).length;

  @override
  Future<List<ChapterReview>> chapterReviews(int bookId) async => [
    for (final c in _chapters.values)
      if (c.bookId == bookId) c,
  ]..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));

  @override
  Future<ChapterReview?> getChapterReview(int bookId, int chapterIndex) async {
    return _chapters[(bookId, chapterIndex)];
  }

  @override
  Future<void> saveBookReview(BookReview review) async {
    _books[review.bookId] = review;
  }

  @override
  Future<void> saveChapterReview(ChapterReview review) async {
    _chapters[(review.bookId, review.chapterIndex)] = review;
  }

  @override
  Future<void> deleteBookReview(int bookId) async {
    _books.remove(bookId);
  }

  @override
  Future<void> deleteChapterReview(int bookId, int chapterIndex) async {
    _chapters.remove((bookId, chapterIndex));
  }
}
