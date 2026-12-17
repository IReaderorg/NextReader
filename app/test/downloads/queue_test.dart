import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';

class MemoryStore implements QueueStore {
  List<DownloadJob> jobs = [];
  bool fail = false;
  @override
  Future<List<DownloadJob>> load() async => jobs;
  @override
  Future<void> save(List<DownloadJob> items) async {
    if (fail) throw StateError('storage failure');
    jobs = items;
  }
}

void main() {
  test('cancel survives late responses, interrupted queue recovery and storage failure', () async {
    final store = MemoryStore();
    store.jobs = [
      DownloadJob(bookId: 2, title: 'A', chapters: [4, 8], completed: 1),
    ];
    final started = Completer<void>();
    final release = Completer<void>();
    var writes = 0;
    final queue = DownloadQueue(store, (id, index, active) async {
      expect(index, 8);
      started.complete();
      await release.future;
      if (active()) writes++;
    });
    addTearDown(queue.dispose);
    await queue.load();
    expect(queue.jobs.single.state, DownloadState.paused);
    expect(started.isCompleted, isFalse);
    store.fail = true;
    await expectLater(queue.resume(2), throwsStateError);
    expect(queue.jobs.single.state, DownloadState.paused);
    store.fail = false;
    await queue.resume(2);
    await started.future;
    await queue.cancel(2);
    release.complete();
    await queue.idle();
    expect(writes, 0);
    expect(store.jobs, isEmpty);
  });

  test('a stalled download never blocks pausing, and its late result cannot resume the queue', () async {
    final store = MemoryStore();
    final ready = Completer<void>();
    final release = Completer<void>();
    final fetched = <int>[];
    final queue = DownloadQueue(store, (id, index, active) async {
      if (!ready.isCompleted) {
        ready.complete();
        await release.future;
      }
      if (active()) fetched.add(index);
    });
    addTearDown(queue.dispose);
    await queue.add(7, 'Rain', [1, 1, 3]);
    await ready.future.timeout(const Duration(seconds: 3));
    await queue.pause(7);
    release.complete();
    await queue.idle();
    expect(fetched, isEmpty);
    expect(store.jobs.single.state, DownloadState.paused);
    await queue.resume(7);
    await queue.idle();
    expect(fetched, [1, 3]);
    expect(store.jobs, isEmpty);
  });

  test(
    'retry persists only unfinished chapters and does not block another book',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = QueuePreferences(prefs);
      final started = Completer<void>();
      final release = Completer<void>();
      final calls = <(int, int)>[];
      final queue = DownloadQueue(store, (id, index, active) async {
        calls.add((id, index));
        if (id == 3 && index == 1) {
          started.complete();
          await release.future;
          throw Exception('must never be shown: internal error');
        }
      });
      await queue.add(3, 'Tide', [0, 1, 2]);
      await started.future;
      await queue.add(17, 'Flowers', [0]);
      release.complete();
      await queue.idle();
      expect(calls, [(3, 0), (3, 1), (17, 0)]);
      expect(queue.jobs.single.state, DownloadState.failed);
      expect(queue.jobs.single.failure, 'Chapter download failed.');
      queue.dispose();
      final resumed = DownloadQueue(
        QueuePreferences(prefs),
        (id, index, active) async => calls.add((id, index)),
      );
      addTearDown(resumed.dispose);
      await resumed.load();
      expect(resumed.jobs.single.completed, 1);
      expect(resumed.jobs.single.state, DownloadState.failed);
      await resumed.resume(3);
      await resumed.idle();
      expect(calls, [(3, 0), (3, 1), (17, 0), (3, 1), (3, 2)]);
      expect(await store.load(), isEmpty);
    },
  );
}
