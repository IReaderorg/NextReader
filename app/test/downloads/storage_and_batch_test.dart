import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/sources/domain/source.dart';

final class _MemoryQueueStore implements QueueStore {
  List<DownloadJob> items = const [];

  @override
  Future<List<DownloadJob>> load() async => List.of(items);

  @override
  Future<void> save(List<DownloadJob> next) async {
    items = List.of(next);
  }
}

void main() {
  test(
    'DownloadQueue batch pauseAll, retryFailed, resumeAll, and clearAll',
    () async {
      final store = _MemoryQueueStore();
      var failBook2 = true;
      final gate = Completer<void>();

      final queue = DownloadQueue(store, (bookId, index, active) async {
        if (bookId == 2 && failBook2) {
          throw const SourceFailure('Network timeout');
        }
        await gate.future;
      });
      addTearDown(queue.dispose);

      // Seed with one failed job and one paused job via initial store.
      store.items = [
        DownloadJob(
          bookId: 1,
          title: 'Book One',
          chapters: const [0, 1],
          state: DownloadState.paused,
        ),
        DownloadJob(
          bookId: 2,
          title: 'Book Two',
          chapters: const [0],
          state: DownloadState.failed,
          failure: 'Network timeout',
        ),
      ];
      await queue.load();
      expect(queue.jobs.length, 2);

      // retryFailed moves only book 2 to queued, keeping book 1 paused.
      failBook2 = false;
      await queue.retryFailed();
      expect(
        queue.jobs.firstWhere((j) => j.bookId == 1).state,
        DownloadState.paused,
      );
      expect(
        queue.jobs.firstWhere((j) => j.bookId == 2).state,
        DownloadState.queued,
      );

      // pauseAll pauses queued jobs without touching others.
      await queue.pauseAll();
      expect(queue.jobs.every((j) => j.state == DownloadState.paused), isTrue);

      // resumeAll moves every paused/failed job to queued.
      await queue.resumeAll();
      expect(queue.jobs.every((j) => j.state == DownloadState.queued), isTrue);

      // clearAll empties the persisted queue.
      await queue.clearAll();
      expect(queue.jobs, isEmpty);
      expect(store.items, isEmpty);
      gate.complete();
    },
  );
}
