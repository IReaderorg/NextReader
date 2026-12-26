/// Local book and chapter reviews persisted on-device.
final class BookReview {
  const BookReview({
    required this.bookId,
    required this.rating,
    required this.headline,
    required this.body,
    this.spoiler = false,
    required this.updatedAt,
    this.storedTimeUs,
  });

  final int bookId;

  /// Star rating from 1 to 5.
  final int rating;
  final String headline;
  final String body;
  final bool spoiler;
  final DateTime updatedAt;

  // Preserve the exact database value on platforms with coarser native clocks.
  final int? storedTimeUs;
  int get versionTimeUs => storedTimeUs ?? updatedAt.microsecondsSinceEpoch;
}

final class ChapterReview {
  const ChapterReview({
    required this.bookId,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.rating,
    required this.note,
    required this.updatedAt,
    this.storedTimeUs,
  });

  final int bookId;
  final int chapterIndex;
  final String chapterTitle;
  final int rating;
  final String note;
  final DateTime updatedAt;

  // Preserve the exact database value on platforms with coarser native clocks.
  final int? storedTimeUs;
  int get versionTimeUs => storedTimeUs ?? updatedAt.microsecondsSinceEpoch;
}

enum ReviewEditIssue { changed, upgrade }

extension BookReviewVersion on BookReview? {
  bool sameVersionAs(BookReview? other) {
    final current = this;
    if (current == null || other == null) return identical(current, other);
    return current.bookId == other.bookId &&
        current.versionTimeUs == other.versionTimeUs &&
        current.rating == other.rating &&
        current.headline == other.headline &&
        current.body == other.body &&
        current.spoiler == other.spoiler;
  }
}

extension ChapterReviewVersion on ChapterReview? {
  bool sameVersionAs(ChapterReview? other) {
    final current = this;
    if (current == null || other == null) return identical(current, other);
    return current.bookId == other.bookId &&
        current.chapterIndex == other.chapterIndex &&
        current.versionTimeUs == other.versionTimeUs &&
        current.rating == other.rating &&
        current.chapterTitle == other.chapterTitle &&
        current.note == other.note;
  }
}

abstract interface class ReviewStore {
  Future<BookReview?> getBookReview(int bookId);
  Future<void> saveBookReview(BookReview review);
  Future<void> deleteBookReview(int bookId);

  Future<int> chapterReviewCount(int bookId);
  Future<List<ChapterReview>> chapterReviews(int bookId);
  Future<ChapterReview?> getChapterReview(int bookId, int chapterIndex);
  Future<void> saveChapterReview(ChapterReview review);
  Future<void> deleteChapterReview(int bookId, int chapterIndex);
}

/// Production clients compare the complete observed version inside the write
/// transaction. A missing replacement removes only that reviewed version.
abstract interface class ReviewedEdits {
  Future<void> changeBookReview(BookReview? expected, BookReview? replacement);
  Future<void> changeChapterReview(
    ChapterReview? expected,
    ChapterReview? replacement,
  );
}

extension ReviewEditing on ReviewStore {
  Future<void> changeBookReview(
    BookReview? expected,
    BookReview? replacement,
  ) async {
    final id = expected?.bookId ?? replacement?.bookId;
    if (id == null || (replacement != null && id != replacement.bookId)) {
      throw ReviewEditIssue.changed;
    }
    if (this case final ReviewedEdits edits) {
      return edits.changeBookReview(expected, replacement);
    }
    // Existing single-client preview stores keep their original interface.
    if (!(await getBookReview(id)).sameVersionAs(expected)) {
      throw ReviewEditIssue.changed;
    }
    return replacement == null
        ? deleteBookReview(id)
        : saveBookReview(replacement);
  }

  Future<void> changeChapterReview(
    ChapterReview? expected,
    ChapterReview? replacement,
  ) async {
    final identity = expected ?? replacement;
    if (identity == null ||
        (replacement != null &&
            (identity.bookId != replacement.bookId ||
                identity.chapterIndex != replacement.chapterIndex))) {
      throw ReviewEditIssue.changed;
    }
    if (this case final ReviewedEdits edits) {
      return edits.changeChapterReview(expected, replacement);
    }
    final saved = await getChapterReview(
      identity.bookId,
      identity.chapterIndex,
    );
    if (!saved.sameVersionAs(expected)) throw ReviewEditIssue.changed;
    return replacement == null
        ? deleteChapterReview(identity.bookId, identity.chapterIndex)
        : saveChapterReview(replacement);
  }
}
