import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/reviews.dart';

/// Persists book and chapter reviews under `reviews.v1` in SharedPreferences
/// (automatically backed by `preferences.json` on nextreader-server).
final class SharedPreferencesReviewsStore implements ReviewStore {
  SharedPreferencesReviewsStore([this._preferences]);

  static const _key = 'reviews.v1';
  final SharedPreferences? _preferences;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  Future<({List<BookReview> books, List<ChapterReview> chapters})>
  _read() async {
    try {
      final prefs = await _store();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) {
        return (books: <BookReview>[], chapters: <ChapterReview>[]);
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (books: <BookReview>[], chapters: <ChapterReview>[]);
      }
      final books = <BookReview>[];
      final rawBooks = decoded['books'];
      if (rawBooks is List) {
        for (final item in rawBooks) {
          final parsed = BookReview.fromJson(item);
          if (parsed != null) books.add(parsed);
        }
      }
      final chapters = <ChapterReview>[];
      final rawChapters = decoded['chapters'];
      if (rawChapters is List) {
        for (final item in rawChapters) {
          final parsed = ChapterReview.fromJson(item);
          if (parsed != null) chapters.add(parsed);
        }
      }
      return (books: books, chapters: chapters);
    } catch (_) {
      return (books: <BookReview>[], chapters: <ChapterReview>[]);
    }
  }

  Future<void> _write(
    List<BookReview> books,
    List<ChapterReview> chapters,
  ) async {
    final prefs = await _store();
    final payload = jsonEncode({
      'books': [for (final b in books) b.toJson()],
      'chapters': [for (final c in chapters) c.toJson()],
    });
    await prefs.setString(_key, payload);
  }

  @override
  Future<BookReview?> getBookReview(int bookId) async {
    final state = await _read();
    for (final review in state.books) {
      if (review.bookId == bookId) return review;
    }
    return null;
  }

  @override
  Future<void> saveBookReview(BookReview review) async {
    final state = await _read();
    state.books.removeWhere((r) => r.bookId == review.bookId);
    state.books.add(review);
    await _write(state.books, state.chapters);
  }

  @override
  Future<void> deleteBookReview(int bookId) async {
    final state = await _read();
    state.books.removeWhere((r) => r.bookId == bookId);
    await _write(state.books, state.chapters);
  }

  @override
  Future<List<ChapterReview>> chapterReviews(int bookId) async {
    final state = await _read();
    final list = [
      for (final item in state.chapters)
        if (item.bookId == bookId) item,
    ]..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));
    return list;
  }

  @override
  Future<ChapterReview?> getChapterReview(int bookId, int chapterIndex) async {
    final state = await _read();
    for (final item in state.chapters) {
      if (item.bookId == bookId && item.chapterIndex == chapterIndex) {
        return item;
      }
    }
    return null;
  }

  @override
  Future<void> saveChapterReview(ChapterReview review) async {
    final state = await _read();
    state.chapters.removeWhere(
      (c) => c.bookId == review.bookId && c.chapterIndex == review.chapterIndex,
    );
    state.chapters.add(review);
    await _write(state.books, state.chapters);
  }

  @override
  Future<void> deleteChapterReview(int bookId, int chapterIndex) async {
    final state = await _read();
    state.chapters.removeWhere(
      (c) => c.bookId == bookId && c.chapterIndex == chapterIndex,
    );
    await _write(state.books, state.chapters);
  }
}
