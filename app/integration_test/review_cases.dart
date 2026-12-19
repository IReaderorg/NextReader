import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/generated/data/kv.dart' show KvEntry;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/data/reviews_store.dart';
import 'package:nextreader/features/library/domain/reviews.dart';

final _when = DateTime.utc(2026, 12, 18, 1, 2, 3, 123, 456);

BookReview _book(int id, {int rating = 4}) => BookReview(
  bookId: id,
  rating: rating,
  headline: 'Strong pacing',
  body: 'A voyage across the sea. 🌊',
  spoiler: true,
  updatedAt: _when,
);

ChapterReview _chapter(int id, int index) => ChapterReview(
  bookId: id,
  chapterIndex: index,
  chapterTitle: index == 0 ? 'Dawn' : 'Dusk',
  rating: 5,
  note: '海 • ${index + 1}',
  updatedAt: _when,
);

void reviewTests() {
  group('Local reviews', () {
    late Directory dir;
    late NativeLibrary library;
    late String db;
    late EngineReviewStore store;
    late int id;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nextreader-reviews-');
      addTearDown(() => dir.delete(recursive: true));
      db = '${dir.path}/library.sqlite3';
      library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      store = EngineReviewStore(database: db);
      id = (await library.saveBook('Sea', 'Ada', [
        (title: 'Dawn', text: 'At dawn.'),
        (title: 'Dusk', text: 'At sunset.'),
      ])).id;
    });

    testWidgets('preserves review identity, counts and independent deletions', (
      tester,
    ) async {
      expect(await store.getBookReview(id), isNull);
      expect(await store.chapterReviewCount(id), 0);
      await Future.wait([
        store.saveBookReview(_book(id)),
        store.saveChapterReview(_chapter(id, 1)),
        store.saveChapterReview(_chapter(id, 0)),
      ]);
      await library.releaseIdleConnections();
      final reopened = EngineReviewStore(database: db);
      final book = (await reopened.getBookReview(id))!;
      expect(book.headline, 'Strong pacing');
      expect(book.body, _book(id).body);
      expect(book.rating, 4);
      expect(book.spoiler, isTrue);
      expect(book.updatedAt, _when);
      expect(await reopened.chapterReviewCount(id), 2);
      final chapters = await reopened.chapterReviews(id);
      expect(chapters.map((c) => c.chapterIndex), [0, 1]);
      expect(chapters.first.updatedAt, _when);
      expect(chapters.last.chapterTitle, 'Dusk');
      expect((await reopened.getChapterReview(id, 1))!.note, '海 • 2');
      await expectLater(
        reopened.saveBookReview(_book(id, rating: 6)),
        throwsA(anything),
      );
      expect((await reopened.getBookReview(id))!.rating, 4);
      await reopened.deleteChapterReview(id, 0);
      expect(await reopened.getChapterReview(id, 0), isNull);
      expect(await reopened.chapterReviewCount(id), 1);
      await reopened.deleteBookReview(id);
      expect(await reopened.getBookReview(id), isNull);
      expect((await reopened.chapterReviews(id)).single.chapterIndex, 1);
      await reopened.saveBookReview(_book(id));
      await library.remove(id);
      expect(await reopened.getBookReview(id), isNull);
      expect(await reopened.chapterReviewCount(id), 0);
    });

    testWidgets('imports a legacy preferences payload once', (tester) async {
      final payload = jsonEncode({
        'books': [
          {
            'bookId': id,
            'headline': 'Strong pacing',
            'body': _book(id).body,
            'spoiler': true,
            'rating': 4,
            'updatedAt': _when.toIso8601String(),
          },
        ],
        'chapters': [
          {
            'bookId': id,
            'chapterIndex': 1,
            'chapterTitle': 'Dusk',
            'rating': 5,
            'note': '海 • 2',
            'updatedAt': _when.toIso8601String(),
          },
        ],
      });
      Future<void> migrate() => api.kvImport(
        db: db,
        entries: [
          KvEntry(
            key: 'flutter.reviews.v1',
            valueType: 'String',
            valueJson: jsonEncode(payload),
          ),
        ],
      );
      await migrate();
      final review = (await store.getBookReview(id))!;
      expect(review.updatedAt, _when);
      expect(review.body, _book(id).body);
      expect(review.spoiler, isTrue);
      expect((await store.getChapterReview(id, 1))!.note, '海 • 2');
      expect(
        (await api.kvGetAll(db: db)).map((entry) => entry.key),
        isNot(contains('flutter.reviews.v1')),
      );
      await store.deleteBookReview(id);
      await store.deleteChapterReview(id, 1);
      await library.releaseIdleConnections();
      await migrate();
      expect(await store.getBookReview(id), isNull);
      expect(await store.chapterReviewCount(id), 0);
    });

    testWidgets('archive restore remaps both review types to the new book', (
      tester,
    ) async {
      await store.saveBookReview(_book(id));
      await store.saveChapterReview(_chapter(id, 1));
      final archive = File('${dir.path}/reviews.nrb');
      await archive.writeAsBytes(await library.backupBytes());
      final restored = NativeLibrary(database: '${dir.path}/restored.sqlite3');
      addTearDown(restored.releaseIdleConnections);
      await restored.saveBook('River', 'Ada', [
        (title: 'Water', text: 'Stream.'),
      ]);
      await restored.restorePath(archive.path, (plan) async => plan.added == 1);
      final destination = (await restored.books()).singleWhere(
        (b) => b.title == 'Sea',
      );
      expect(destination.id, isNot(id));
      final reviews = EngineReviewStore(database: restored.database);
      expect((await reviews.getBookReview(destination.id))!.updatedAt, _when);
      expect(
        (await reviews.getChapterReview(destination.id, 1))!.note,
        '海 • 2',
      );
      expect(await reviews.getBookReview(id), isNull);
      expect(await reviews.chapterReviewCount(id), 0);
    });
  });
}
