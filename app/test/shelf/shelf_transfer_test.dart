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
        books,
        TransferKind.unread,
        cancelled: () => queue.isNotEmpty,
      );
      expect(queue, {
        1: [2],
      });
      expect(report.amount, 1);
      expect(report.stopped, isTrue);
      final refreshed = await operations.run(
        books,
        TransferKind.refresh,
        cancelled: () => false,
      );
      expect(refreshed.amount, 3);
    },
  );
}
