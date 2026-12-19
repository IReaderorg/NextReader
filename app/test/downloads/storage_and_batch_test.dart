import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';

import 'queue_probe.dart';

void main() {
  test(
    'batch actions send one command and start only explicitly resumed work',
    () async {
      final store = QueueProbe();
      final queue = DownloadQueue(store);
      addTearDown(queue.dispose);
      store.response = const DownloadSnapshot(
        revision: 1,
        jobs: [paused, failed],
      );
      await queue.load();
      expect(store.starts, 0);

      const retry = DownloadJob(
        bookId: 3,
        title: 'Garden',
        total: 6,
        completed: 4,
        state: DownloadState.queued,
      );
      store.response = const DownloadSnapshot(
        revision: 2,
        jobs: [paused, retry],
        wakeAfterMs: 300,
      );
      await queue.retryFailed();
      expect(queue.jobs.first.state, DownloadState.paused);
      expect(queue.jobs.last.completed, 4);
      expect(store.starts, 1);

      const waiting = DownloadJob(
        bookId: 3,
        title: 'Garden',
        total: 6,
        completed: 4,
        state: DownloadState.paused,
      );
      store.response = const DownloadSnapshot(
        revision: 3,
        jobs: [paused, waiting],
      );
      await queue.pauseAll();
      expect(queue.jobs.every((j) => j.state == DownloadState.paused), isTrue);
      expect(store.starts, 1);

      store.response = const DownloadSnapshot(
        revision: 4,
        jobs: [active, retry],
        wakeAfterMs: 300,
      );
      await queue.resumeAll();
      expect(queue.jobs.every((j) => j.state == DownloadState.queued), isTrue);
      expect(store.starts, 2);

      store.response = const DownloadSnapshot(revision: 5);
      await queue.clearAll();
      expect(queue.jobs, isEmpty);
      expect(store.starts, 2);
      expect(store.actions, [
        (DownloadAction.retryFailed, null),
        (DownloadAction.pause, null),
        (DownloadAction.resume, null),
        (DownloadAction.cancel, null),
      ]);
    },
  );
}
