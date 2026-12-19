/// Local book and chapter reviews persisted on-device.
final class BookReview {
  const BookReview({
    required this.bookId,
    required this.rating,
    required this.headline,
    required this.body,
    this.spoiler = false,
    required this.updatedAt,
  });

  final int bookId;

  /// Star rating from 1 to 5.
  final int rating;
  final String headline;
  final String body;
  final bool spoiler;
  final DateTime updatedAt;
}

final class ChapterReview {
  const ChapterReview({
    required this.bookId,
    required this.chapterIndex,
    required this.chapterTitle,
    required this.rating,
    required this.note,
    required this.updatedAt,
  });

  final int bookId;
  final int chapterIndex;
  final String chapterTitle;
  final int rating;
  final String note;
  final DateTime updatedAt;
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
