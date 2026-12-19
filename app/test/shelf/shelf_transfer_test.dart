import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_transfer.dart';

void main() {
  test(
    'download unread skips local and complete chapters and stops between books',
    () async {
      final queue = <int, List<int>>{};
      final books = List.generate(
        4,
        (id) => Book(id: id, title: 'Title', author: 'a', count: 3),
      );
      final operations = ShelfTransfer(
        shelfPage: (ids) async => [for (final id in ids) books[id]],
        linkedIds: () async => [1, 2, 3],
        contents: (id) async => [
          (title: 'Here', available: true, bookmarked: false, wasRead: false),
          (title: 'Read', available: false, bookmarked: false, wasRead: true),
          (
            title: 'Unread',
            available: false,
            bookmarked: false,
            wasRead: false,
          ),
        ],
        download: (book, chapters) async {
          queue[book.id] = chapters.toList();
        },
        refresh: (id, cancelled) async => 1,
      );
      final report = await operations.run(
        books.map((b) => b.id),
        TransferKind.unread,
        cancelled: () => queue.isNotEmpty,
      );
      expect(queue, {
        1: [2],
      });
      expect(report.amount, 1);
      expect(report.stopped, isTrue);
      final refreshed = await operations.run(
        books.map((b) => b.id),
        TransferKind.refresh,
        cancelled: () => false,
      );
      expect(refreshed.amount, 3);
    },
  );
  test('hydrates bounded batches for downloads and refreshes by ID without reading pages', () async {
    final batches = <int>[];
    final ids = List.generate(500, (i) => i + 1);
    final operations = ShelfTransfer(
      linkedIds: () async => ids,
      shelfPage: (page) async {
        batches.add(page.length);
        return [
          for (final id in page)
            Book(id: id, title: 'Entry', author: '', count: 1),
        ];
      },
      contents: (_) async => [
        (title: 'Missing', available: false, bookmarked: false, wasRead: false),
      ],
      download: (_, _) async {},
      refresh: (id, cancelled) async => 1,
    );
    expect(
      (await operations.run(
        ids,
        TransferKind.refresh,
        cancelled: () => false,
      )).amount,
      500,
    );
    expect(batches, isEmpty);
    expect(
      (await operations.run(
        ids,
        TransferKind.all,
        cancelled: () => false,
      )).amount,
      500,
    );
    expect(batches, [128, 128, 128, 116]);
  });
}
