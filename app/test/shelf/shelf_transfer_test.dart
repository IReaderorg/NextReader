import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_transfer.dart';

void main() {
  test(
    'download all sends ordered IDs directly and totals engine results',
    () async {
      final ids = List.generate(500, (i) => 500 - i);
      final batches = <List<int>>[];
      final operations = ShelfTransfer(
        download: (ids, {required unreadOnly}) async {
          expect(unreadOnly, isFalse);
          batches.add(ids);
          return (selected: 9, failed: 2);
        },
        refresh: ({required bookIds, required cancelled}) async =>
            fail('Unexpected refresh.'),
      );
      final report = await operations.run(
        ids,
        TransferKind.all,
        cancelled: () => false,
      );
      expect(batches.map((e) => e.length), [128, 128, 128, 116]);
      expect(batches.expand((e) => e), ids);
      expect(report, (amount: 36, failed: 8, stopped: false));
    },
  );

  test('download unread stops between committed batches', () async {
    var calls = 0;
    final operations = ShelfTransfer(
      download: (ids, {required unreadOnly}) async {
        calls++;
        expect(unreadOnly, isTrue);
        expect(ids, List.generate(128, (i) => i + 1));
        return (selected: 3, failed: 1);
      },
      refresh: ({required bookIds, required cancelled}) async =>
          fail('Unexpected refresh.'),
    );
    final report = await operations.run(
      List.generate(129, (i) => i + 1),
      TransferKind.unread,
      cancelled: () => calls > 0,
    );
    expect(calls, 1);
    expect(report, (amount: 3, failed: 1, stopped: true));
  });

  test(
    'empty or already stopped selections never dispatch a command',
    () async {
      final operations = ShelfTransfer(
        download: (_, {required unreadOnly}) async => fail('Unexpected batch.'),
        refresh: ({required bookIds, required cancelled}) async =>
            fail('Unexpected refresh.'),
      );
      final empty = await operations.run(
        [],
        TransferKind.all,
        cancelled: () => false,
      );
      final stopped = await operations.run(
        [1],
        TransferKind.unread,
        cancelled: () => true,
      );
      expect(empty, (amount: 0, failed: 0, stopped: false));
      expect(stopped, (amount: 0, failed: 0, stopped: true));
    },
  );

  test(
    'a rejected batch keeps the typed issue and stops further submissions',
    () async {
      var calls = 0;
      const failure = DownloadException(DownloadIssue.storage);
      final operations = ShelfTransfer(
        download: (_, {required unreadOnly}) async {
          calls++;
          if (calls == 2) throw failure;
          return (selected: 1, failed: 0);
        },
        refresh: ({required bookIds, required cancelled}) async =>
            fail('Unexpected refresh.'),
      );
      await expectLater(
        operations.run(
          List.generate(300, (i) => i + 1),
          TransferKind.unread,
          cancelled: () => false,
        ),
        throwsA(same(failure)),
      );
      expect(calls, 2);
    },
  );

  test('category refresh delegates the ordered selection and cancellation to one operation', () async {
    var stopped = false;
    var calls = 0;
    final operations = ShelfTransfer(
      download: (_, {required unreadOnly}) async =>
          fail('Unexpected download.'),
      refresh: ({required bookIds, required cancelled}) async {
        calls++;
        expect(bookIds, [5, 1, 2, 3, 4]);
        expect(cancelled(), isFalse);
        stopped = true;
        expect(cancelled(), isTrue);
        return (added: 4, checked: 3, failed: 1);
      },
    );
    final report = await operations.run(
      [5, 1, 2, 3, 4],
      TransferKind.refresh,
      cancelled: () => stopped,
    );
    expect(calls, 1);
    expect(report, (amount: 4, failed: 1, stopped: true));
  });
}
