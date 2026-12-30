import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/downloads/data/preview_downloads.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/preview.dart';

import 'queue_probe.dart';
import 'source_library_test.dart' show TestCatalog;

class _ControlProbe extends QueueProbe implements ReviewedDownloadStore {
  final commands = <(int, DownloadAction)>[];
  @override
  Future<List<String>?> reviewControls({
    required int revision,
    required List<int> bookIds,
  }) async => [for (final id in bookIds) 'review-$id'];

  @override
  Future<DownloadSnapshot> controlReviewed(
    DownloadAction operation, {
    required int bookId,
    required String review,
  }) async {
    expect(review, 'review-$bookId');
    commands.add((bookId, operation));
    return response = DownloadSnapshot(
      revision: response.revision + 1,
      jobs: response.jobs.where((job) => job.bookId != bookId).toList(),
    );
  }

  @override
  Future<DownloadSnapshot> clearReviewed({required int revision}) =>
      throw StateError('Must not clear other jobs');
}

void main() {
  late QueueProbe store;
  late DownloadQueue queue;

  setUp(() {
    store = QueueProbe();
    queue = DownloadQueue(store);
    addTearDown(queue.dispose);
  });

  test(
    'a superseded legacy resume still nudges the worker without a queue error',
    () async {
      store.response = const DownloadSnapshot(revision: 1, jobs: [paused]);
      await queue.load();
      final controls = await queue.reviewControls(
        revision: 1,
        bookIds: [paused.bookId],
      );
      final started = Completer<void>();
      final reply = Completer<DownloadSnapshot>();
      store.response = const DownloadSnapshot(
        revision: 2,
        jobs: [active],
        wakeAfterMs: 350,
      );
      store.onWork = () {
        started.complete();
        return reply.future;
      };
      final resume = controls[paused.bookId]!(DownloadAction.resume);
      await started.future;
      store.response = const DownloadSnapshot(
        revision: 4,
        jobs: [active],
        wakeAfterMs: 350,
      );
      await queue.load();
      reply.complete(store.response);
      await expectLater(
        resume,
        throwsA(
          isA<DownloadException>().having(
            (e) => e.issue,
            'issue',
            DownloadIssue.stale,
          ),
        ),
      );
      expect(queue.revision, 4);
      expect(queue.issue, isNull);
      expect(store.starts, 1);
    },
  );

  test(
    'notification commands never fall back to an unreviewed queue',
    () async {
      store.response = const DownloadSnapshot(revision: 1, jobs: [active]);
      await queue.load();
      await expectLater(
        queue.controlNotice(
          revision: 1,
          state: DownloadState.queued,
          action: DownloadAction.cancel,
          current: () => true,
        ),
        throwsA(isA<DownloadException>()),
      );
      expect(store.actions, isEmpty);
    },
  );

  test('notification cancel reviews the exact shown jobs and leaves paused ones alone', () async {
    final reviewed = _ControlProbe();
    final current = DownloadQueue(reviewed);
    addTearDown(current.dispose);
    reviewed.response = const DownloadSnapshot(
      revision: 5,
      jobs: [
        active,
        DownloadJob(
          bookId: 901,
          title: 'Keep',
          state: DownloadState.paused,
          total: 2,
          completed: 1,
        ),
      ],
    );
    await current.load();
    await current.controlNotice(
      revision: 5,
      state: DownloadState.queued,
      action: DownloadAction.cancel,
      current: () => true,
    );
    expect(reviewed.commands, [(active.bookId, DownloadAction.cancel)]);
    expect(reviewed.starts, 0);
    expect(reviewed.actions, isEmpty);
    expect(current.jobs.single.bookId, 901);
    await expectLater(
      current.controlNotice(
        revision: 5,
        state: DownloadState.paused,
        action: DownloadAction.resume,
        current: () => true,
      ),
      throwsA(isA<DownloadException>()),
    );
    expect(reviewed.commands, hasLength(1));
  });

  test(
    'preview ignores local and complete books and never fabricates downloads',
    () async {
      final library = PreviewLibrary();
      final preview = PreviewDownloads(library);
      final local = (await library.books()).first;
      final catalog = TestCatalog();
      final linked = await library.linkSource('preview', catalog.current);
      final ids = [local.id, linked.id];
      final unavailable = throwsA(
        isA<DownloadException>().having(
          (error) => error.issue,
          'issue',
          DownloadIssue.unavailable,
        ),
      );
      await expectLater(preview.addBooks(ids, unreadOnly: false), unavailable);
      expect((await preview.load()).jobs, isEmpty);
      await library.markShelfRead([linked.id], true);
      expect((await preview.addBooks(ids, unreadOnly: true)).failed, 0);
      await expectLater(preview.addBooks(ids, unreadOnly: false), unavailable);
      for (final (index, chapter) in catalog.chapters.indexed) {
        await library.storeLinked(linked.id, 0, index, chapter.url, 'Saved');
      }
      expect((await preview.addBooks(ids, unreadOnly: false)).failed, 0);
      expect(catalog.calls, isEmpty);
    },
  );

  test('repair starts only accepted work, even after disposal', () async {
    const report = [(index: 2, token: 'opaque')];
    store.onRepair = () async =>
        throw const DownloadException(DownloadIssue.stale);
    await expectLater(
      queue.repair(2, report),
      throwsA(isA<DownloadException>()),
    );
    expect(store.starts, 0);
    final pending = Completer<DownloadSnapshot>();
    store.onRepair = () => pending.future;
    final command = queue.repair(2, report);
    queue.dispose();
    pending.complete(
      const DownloadSnapshot(revision: 1, jobs: [active], wakeAfterMs: 300),
    );
    await command;
    expect(store.starts, 1);
    expect(store.adds, isEmpty);
    expect(store.excludes, isEmpty);
    expect(store.repairs.last.$2, report);
  });

  test(
    'a shelf batch publishes one snapshot and starts at most one worker',
    () async {
      store.response = const DownloadSnapshot(
        revision: 1,
        jobs: [active],
        wakeAfterMs: 300,
      );
      store.onAddBooks = () async =>
          (queue: store.response, selected: 7, failed: 1);
      store.onWork = () async {
        expect(queue.jobs.single, active);
        return const DownloadSnapshot(revision: 2, jobs: [paused]);
      };
      final result = await queue.addBooks([2, 4, 6], unreadOnly: true);
      expect(store.selections.single.$1, [2, 4, 6]);
      expect(store.selections.single.$2, isTrue);
      expect(result, (selected: 7, failed: 1));
      expect(store.starts, 1);
      expect(queue.jobs.single, paused);
      store.response = const DownloadSnapshot(revision: 3, jobs: [paused]);
      await queue.addBooks([2], unreadOnly: false);
      expect(store.starts, 1);
      expect(store.adds, isEmpty);
      expect(store.actions, isEmpty);
    },
  );

  test(
    'empty selections keep unrelated interrupted work available for retry',
    () async {
      store.response = const DownloadSnapshot(
        revision: 1,
        jobs: [active],
        wakeAfterMs: 300,
      );
      store.onAddBooks = () async =>
          (queue: store.response, selected: 1, failed: 0);
      store.onWork = () async =>
          throw const DownloadException(DownloadIssue.busy);
      await expectLater(
        queue.addBooks([2], unreadOnly: false),
        throwsA(isA<DownloadException>()),
      );
      expect(queue.issue, DownloadIssue.busy);
      store.onAddBooks = null;
      await queue.addBooks([8], unreadOnly: true);
      expect(store.starts, 1);
      expect(queue.issue, DownloadIssue.busy);
      expect(queue.jobs.single, active);
      store.onWork = null;
      await queue.retry();
      expect(store.starts, 2);
      expect(queue.issue, isNull);
    },
  );

  test('cancelling another job preserves a busy foreground restart', () async {
    store.response = const DownloadSnapshot(
      revision: 1,
      jobs: [paused, failed],
    );
    await queue.load();
    store.response = const DownloadSnapshot(
      revision: 2,
      jobs: [active, failed],
      wakeAfterMs: 350,
    );
    store.onWork = () async =>
        throw const DownloadException(DownloadIssue.busy);
    await expectLater(
      queue.resume(active.bookId),
      throwsA(isA<DownloadException>()),
    );
    expect(queue.issue, DownloadIssue.busy);

    // Removing the failed job advances the clock without starting a worker.
    store.response = const DownloadSnapshot(
      revision: 3,
      jobs: [active],
      wakeAfterMs: 350,
    );
    await queue.cancel(failed.bookId);
    await queue.load();
    expect(queue.revision, 3);
    expect(queue.jobs.single, active);
    expect(store.starts, 1);
    expect(queue.issue, DownloadIssue.busy);

    store.onWork = null;
    await queue.retry();
    expect(store.starts, 2);
    expect(queue.issue, isNull);
  });

  test(
    'a successful restart survives a newer unrelated cancellation',
    () async {
      const before = DownloadSnapshot(
        revision: 1,
        jobs: [active, failed],
        wakeAfterMs: 350,
      );
      store.response = before;
      store.onWork = () async =>
          throw const DownloadException(DownloadIssue.busy);
      await expectLater(queue.retry(), throwsA(isA<DownloadException>()));
      final started = Completer<void>();
      final reply = Completer<DownloadSnapshot>();
      store.onWork = () {
        started.complete();
        return reply.future;
      };
      final restart = queue.retry();
      await started.future;
      store.response = const DownloadSnapshot(
        revision: 2,
        jobs: [active],
        wakeAfterMs: 350,
      );
      await queue.cancel(failed.bookId);
      expect(queue.issue, DownloadIssue.busy);
      reply.complete(before);
      await restart;
      expect(queue.issue, isNull);
      expect(queue.revision, 2);
      expect(queue.jobs.single, active);
      expect(store.starts, 2);
    },
  );

  testWidgets('a pre-restart poll error cannot stop the restarted queue', (
    tester,
  ) async {
    store.response = const DownloadSnapshot(
      revision: 1,
      jobs: [active],
      wakeAfterMs: 350,
    );
    final poll = Completer<DownloadSnapshot?>();
    store.onPoll = () => poll.future;
    final subscription = queue.changes.listen((_) {});
    addTearDown(subscription.cancel);
    await queue.load();
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.polls, [1]);
    await queue.retry();
    poll.completeError(const DownloadException(DownloadIssue.storage));
    await tester.pump();
    expect(queue.issue, isNull);
    store.onPoll = () async => const DownloadSnapshot(revision: 2);
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.polls, [1, 1]);
    expect(queue.jobs, isEmpty);
    expect(store.starts, 1);
  });

  test('a late busy worker follows only its still pending job', () async {
    final attempt = Completer<DownloadSnapshot>();
    final started = Completer<void>();
    store.response = const DownloadSnapshot(
      revision: 1,
      jobs: [active, failed],
      wakeAfterMs: 350,
    );
    store.onWork = () {
      started.complete();
      return attempt.future;
    };
    final result = expectLater(
      queue.resume(active.bookId),
      throwsA(isA<DownloadException>()),
    );
    await started.future;
    store.response = const DownloadSnapshot(
      revision: 2,
      jobs: [active],
      wakeAfterMs: 350,
    );
    await queue.cancel(failed.bookId);
    attempt.completeError(const DownloadException(DownloadIssue.busy));
    await result;
    expect(queue.issue, DownloadIssue.busy);
    store.response = const DownloadSnapshot(revision: 3, jobs: [paused]);
    await queue.pause(active.bookId);
    expect(queue.issue, isNull);
    expect(queue.jobs.single.state, DownloadState.paused);
  });

  test(
    'a newer start retires a late busy response for the same revision',
    () async {
      final attempt = Completer<DownloadSnapshot>();
      final started = Completer<void>();
      store.response = const DownloadSnapshot(
        revision: 1,
        jobs: [active],
        wakeAfterMs: 350,
      );
      store.onWork = () {
        started.complete();
        return attempt.future;
      };
      final result = expectLater(
        queue.resume(active.bookId),
        throwsA(isA<DownloadException>()),
      );
      await started.future;
      store.onWork = null;
      await queue.retry();
      attempt.completeError(const DownloadException(DownloadIssue.busy));
      await result;
      expect(queue.issue, isNull);
      expect(store.starts, 2);
    },
  );

  test('closing the shelf cannot strand an accepted batch', () async {
    final pending = Completer<DownloadSelection>();
    store.onAddBooks = () => pending.future;
    final adding = queue.addBooks([2], unreadOnly: false);
    queue.dispose();
    pending.complete((
      queue: const DownloadSnapshot(
        revision: 1,
        jobs: [active],
        wakeAfterMs: 300,
      ),
      selected: 1,
      failed: 0,
    ));
    await adding;
    expect(store.starts, 1);
    expect(queue.jobs, isEmpty);
  });

  test('a delayed batch cannot overwrite a newer cancellation', () async {
    final pending = Completer<DownloadSelection>();
    store.onAddBooks = () => pending.future;
    final adding = queue.addBooks([2], unreadOnly: false);
    store.response = const DownloadSnapshot(revision: 3);
    await queue.clearAll();
    pending.complete((
      queue: const DownloadSnapshot(
        revision: 2,
        jobs: [active],
        wakeAfterMs: 300,
      ),
      selected: 1,
      failed: 0,
    ));
    await adding;
    expect(store.starts, 1);
    expect(queue.jobs, isEmpty);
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
