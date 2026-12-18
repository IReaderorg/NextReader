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

  String formatForShare(String bookTitle) {
    final stars = '★' * rating.clamp(1, 5) + '☆' * (5 - rating.clamp(1, 5));
    final lines = <String>[
      '$bookTitle — $stars ($rating/5)',
      if (headline.trim().isNotEmpty) headline.trim(),
      if (body.trim().isNotEmpty) body.trim(),
    ];
    return lines.join('\n');
  }

  Map<String, Object?> toJson() => {
    'bookId': bookId,
    'rating': rating,
    'headline': headline,
    'body': body,
    'spoiler': spoiler,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  static BookReview? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final rating = raw['rating'];
    final headline = raw['headline'];
    final body = raw['body'];
    final updated = raw['updatedAt'];
    if (bookId is! int || rating is! int || rating < 1 || rating > 5) {
      return null;
    }
    return BookReview(
      bookId: bookId,
      rating: rating,
      headline: headline is String ? headline : '',
      body: body is String ? body : '',
      spoiler: raw['spoiler'] == true,
      updatedAt: updated is String
          ? (DateTime.tryParse(updated) ?? DateTime.now().toUtc())
          : DateTime.now().toUtc(),
    );
  }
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

  Map<String, Object?> toJson() => {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'chapterTitle': chapterTitle,
    'rating': rating,
    'note': note,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  static ChapterReview? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final index = raw['chapterIndex'];
    final rating = raw['rating'];
    if (bookId is! int || index is! int || rating is! int) return null;
    if (rating < 1 || rating > 5) return null;
    final updated = raw['updatedAt'];
    return ChapterReview(
      bookId: bookId,
      chapterIndex: index,
      chapterTitle: raw['chapterTitle'] is String
          ? raw['chapterTitle'] as String
          : 'Chapter ${index + 1}',
      rating: rating,
      note: raw['note'] is String ? raw['note'] as String : '',
      updatedAt: updated is String
          ? (DateTime.tryParse(updated) ?? DateTime.now().toUtc())
          : DateTime.now().toUtc(),
    );
  }
}

abstract interface class ReviewStore {
  Future<BookReview?> getBookReview(int bookId);
  Future<void> saveBookReview(BookReview review);
  Future<void> deleteBookReview(int bookId);

  Future<List<ChapterReview>> chapterReviews(int bookId);
  Future<ChapterReview?> getChapterReview(int bookId, int chapterIndex);
  Future<void> saveChapterReview(ChapterReview review);
  Future<void> deleteChapterReview(int bookId, int chapterIndex);
}
