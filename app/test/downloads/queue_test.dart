import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';

import 'queue_probe.dart';

void main() {
  late QueueProbe store;
  late DownloadQueue queue;

  setUp(() {
    store = QueueProbe();
    queue = DownloadQueue(store);
    addTearDown(queue.dispose);
  });

  test(
    'loading paused work is passive and failed actions keep the last snapshot',
    () async {
      store.response = const DownloadSnapshot(revision: 1, jobs: [paused]);
      await queue.load();
      expect(queue.jobs.single.completed, 1);
      expect(store.starts, 0);
      store.onControl = (_, _) async =>
          throw const DownloadException(DownloadIssue.storage);
      await expectLater(queue.resume(2), throwsA(isA<DownloadException>()));
      expect(queue.jobs.single.state, DownloadState.paused);
      expect(store.starts, 0);
      store.onControl = null;
      store.response = const DownloadSnapshot(
        revision: 2,
        jobs: [active],
        wakeAfterMs: 240,
      );
      await queue.resume(2);
      expect(store.starts, 1);
      expect(queue.jobs.single, active);
    },
  );

  test('a failed worker start retries only on explicit action and never resumes paused jobs', () async {
    store.response = const DownloadSnapshot(
      revision: 1,
      jobs: [active],
      wakeAfterMs: 350,
    );
    store.onWork = () async =>
        throw const DownloadException(DownloadIssue.busy);
    await expectLater(queue.add(2, [1]), throwsA(isA<DownloadException>()));
    await queue.load();
    expect(store.starts, 1);
    expect(queue.issue, DownloadIssue.busy);
    store.onWork = null;
    await queue.retry();
    expect(store.starts, 2);
    expect(queue.issue, isNull);
    store.response = const DownloadSnapshot(revision: 2, jobs: [paused]);
    await queue.retry();
    expect(store.starts, 2);
    expect(queue.jobs.single, paused);
  });

  test(
    'an accepted add starts the worker even after a newer unrelated response',
    () async {
      final slowAdd = Completer<DownloadSnapshot>();
      store.onAdd = () => slowAdd.future;
      final adding = queue.add(2, [1]);
      store.response = const DownloadSnapshot(revision: 3, jobs: [paused]);
      await queue.load();
      slowAdd.complete(
        const DownloadSnapshot(revision: 2, jobs: [active], wakeAfterMs: 300),
      );
      await adding;
      expect(store.starts, 1);
      expect(queue.jobs.single, paused);
    },
  );

  test('disposing the observer cannot strand an accepted request', () async {
    final slowAdd = Completer<DownloadSnapshot>();
    store.onAdd = () => slowAdd.future;
    final adding = queue.add(2, [1]);
    queue.dispose();
    slowAdd.complete(
      const DownloadSnapshot(revision: 1, jobs: [active], wakeAfterMs: 300),
    );
    await adding;
    expect(store.starts, 1);
    expect(queue.jobs, isEmpty);
  });

  test('a late worker startup cannot restore a cancelled queue', () async {
    final started = Completer<void>();
    final delayed = Completer<DownloadSnapshot>();
    const queued = DownloadSnapshot(
      revision: 1,
      jobs: [active],
      wakeAfterMs: 240,
    );
    store.response = queued;
    store.onWork = () {
      started.complete();
      return delayed.future;
    };
    final adding = queue.add(2, [1, 1, 2]);
    await started.future;
    store.response = const DownloadSnapshot(revision: 2);
    await queue.cancel(2);
    delayed.complete(queued);
    await adding;
    expect(store.adds.single.$2, [1, 1, 2]);
    expect(store.actions, [(DownloadAction.cancel, 2)]);
    expect(queue.jobs, isEmpty);
  });

  testWidgets(
    'polls only while observed, respects wake intervals and ignores stale progress',
    (tester) async {
      const queued = DownloadSnapshot(
        revision: 1,
        jobs: [active],
        wakeAfterMs: 240,
      );
      store.response = queued;
      await queue.load();
      await tester.pump(const Duration(seconds: 1));
      expect(store.polls, isEmpty);
      final subscription = queue.changes.listen((_) {});
      addTearDown(subscription.cancel);
      final pending = Completer<DownloadSnapshot?>();
      store.onPoll = () => pending.future;
      await tester.pump(const Duration(milliseconds: 239));
      expect(store.polls, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(seconds: 2));
      expect(store.polls, [1]);
      store.response = const DownloadSnapshot(revision: 2, jobs: [paused]);
      await queue.pause(2);
      pending.complete(queued);
      await tester.pump(const Duration(seconds: 2));
      expect(queue.jobs.single, paused);
      expect(store.polls, [1]);
      expect(store.starts, 0);
    },
  );

  testWidgets(
    'unchanged polls repeat until completion and errors can be retried',
    (tester) async {
      final subscription = queue.changes.listen((_) {});
      addTearDown(subscription.cancel);
      store.response = const DownloadSnapshot(
        revision: 4,
        jobs: [active],
        wakeAfterMs: 200,
      );
      await queue.load();
      await tester.pump(const Duration(milliseconds: 200));
      store.onPoll = () async =>
          throw const DownloadException(DownloadIssue.busy);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(seconds: 2));
      expect(queue.issue, DownloadIssue.busy);
      expect(store.polls, [4, 4]);
      store.onPoll = () async => const DownloadSnapshot(revision: 5);
      await queue.retry();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(seconds: 2));
      expect(store.polls, [4, 4, 4]);
      expect(queue.issue, isNull);
      expect(queue.jobs, isEmpty);
    },
  );

  test(
    'only explicit resume of the challenged book opens verification',
    () async {
      var requests = 0;
      const waiting = DownloadJob(
        bookId: 3,
        title: 'Book',
        total: 2,
        completed: 1,
        state: DownloadState.failed,
        failure: DownloadFailure.verification,
      );
      store.response = DownloadSnapshot(
        revision: 1,
        jobs: const [paused, waiting],
        verification: DownloadVerification(3, () async {
          requests++;
          if (requests == 1) {
            throw const DownloadException(DownloadIssue.verification);
          }
          return const DownloadSnapshot(
            revision: 2,
            jobs: [active],
            wakeAfterMs: 240,
          );
        }),
      );
      await queue.load();
      await queue.resume(2);
      expect(requests, 0);
      await expectLater(queue.resume(3), throwsA(isA<DownloadException>()));
      expect(queue.jobs.last.failure, DownloadFailure.verification);
      expect(store.starts, 0);
      store.onWork = () async => const DownloadSnapshot(revision: 3);
      await queue.resume(3);
      expect(requests, 2);
      expect(store.actions, [(DownloadAction.resume, 2)]);
      expect(store.starts, 1);
      expect(queue.jobs, isEmpty);
    },
  );
}
