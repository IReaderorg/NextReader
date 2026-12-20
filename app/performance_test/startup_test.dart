import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library_diagnostics.dart';
import 'package:path/path.dart' as path;

import 'startup/clock.dart';
import 'startup/fixture.dart';
import 'startup/upgrade.dart';

void main() {
  test(
    'review a previous startup fixture only on a private copy with its WAL',
    () async {
      final root = await Directory.systemTemp.createTemp('startup-review-');
      final db = File(path.join(root.path, 'library.sqlite3'));
      final wal = File('${db.path}-wal');
      final shm = File('${db.path}-shm');
      addTearDown(() => root.delete(recursive: true));
      await db.writeAsString('original');
      await wal.writeAsString('committed');
      await shm.writeAsString('transient');

      Future<int> review(File copy) async {
        expect(copy.parent.path, isNot(db.parent.path));
        expect(await copy.readAsString(), 'original');
        expect(await File('${copy.path}-wal').readAsString(), 'committed');
        expect(await File('${copy.path}-shm').exists(), isFalse);
        await copy.writeAsString('migrated');
        await File('${copy.path}-wal').delete();
        return 4;
      }

      expect(await reviewStartupCopy(db, review), 4);
      await expectLater(
        reviewStartupCopy(db, (file) async {
          await review(file);
          throw StateError('unexpected chapter');
        }),
        throwsStateError,
      );
      expect(await db.readAsString(), 'original');
      expect(await wal.readAsString(), 'committed');
      expect(await shm.readAsString(), 'transient');
      expect(await root.list().length, 3);

      var called = false;
      Future<int> refused(File _) async {
        called = true;
        return 0;
      }

      final journal = await File('${db.path}-journal').create();
      await expectLater(reviewStartupCopy(db, refused), throwsStateError);
      await journal.delete();
      final large = await wal.open(mode: FileMode.append);
      await large.truncate(32 * 1024 * 1024);
      await large.close();
      await expectLater(reviewStartupCopy(db, refused), throwsStateError);
      expect(called, isFalse);
      await wal.delete();
      await expectLater(
        reviewStartupCopy(db, (file) async {
          await wal.writeAsString('changed');
          return 0;
        }),
        throwsStateError,
      );
      expect(await db.readAsString(), 'original');
    },
  );

  test('only known older startup schemas can enter private review', () {
    for (final status in LibraryHealth.values) {
      for (final schema in [0, 22, 23, 24, 25, 26, 27]) {
        final snapshot = LibraryDiagnostics(status, schemaVersion: schema);
        final review = reviewableStartupFixture(snapshot);
        expect(
          review,
          status == LibraryHealth.needsUpgrade && {23, 24}.contains(schema),
          reason: '$status schema $schema',
        );
        if (review) {
          expect(
            () => fixtureSize(snapshot, allowPartial: true),
            throwsStateError,
          );
        }
      }
    }
  });

  test('only an exact local prefix can be a resumable startup fixture', () {
    LibraryDiagnostics snapshot(
      int count, {
      int linked = 0,
      int queued = 0,
      int missing = 0,
      LibraryHealth status = LibraryHealth.healthy,
    }) => LibraryDiagnostics(
      status,
      counts: (
        books: count,
        linkedBooks: linked,
        chapters: count * perBook,
        downloadedChapters: count * perBook - missing,
        unreadChapters: count * perBook,
        categories: 0,
        queuedDownloads: queued,
      ),
    );
    for (final n in [0, 1, books - 1]) {
      expect(fixtureSize(snapshot(n), allowPartial: true), n);
      expect(
        () => fixtureSize(snapshot(n), allowPartial: false),
        throwsStateError,
      );
    }
    expect(fixtureSize(snapshot(books), allowPartial: false), books);
    for (final invalid in [
      snapshot(1, linked: 1),
      snapshot(2, queued: 1),
      snapshot(books + 1),
      snapshot(books, missing: 1),
      snapshot(0, status: LibraryHealth.damaged),
      snapshot(1, status: LibraryHealth.needsUpgrade),
    ]) {
      expect(() => fixtureSize(invalid, allowPartial: true), throwsStateError);
    }
    for (final (state, reason) in [
      (snapshot(1, status: LibraryHealth.needsUpgrade), Step.upgrade),
      (snapshot(1, status: LibraryHealth.newerSchema), Step.newer),
      (snapshot(1, status: LibraryHealth.damaged), Step.health),
      (snapshot(1, status: LibraryHealth.missing), Step.missing),
      (snapshot(books, linked: 1), Step.totals),
      (snapshot(books, queued: 1), Step.totals),
      (snapshot(books, missing: 1), Step.totals),
      (snapshot(1), Step.incomplete),
    ]) {
      Step? stage;
      expect(
        () => fixtureSize(
          state,
          allowPartial: false,
          mark: (step) => stage = step,
        ),
        throwsStateError,
      );
      expect(stage, reason);
    }
  });

  test(
    'clock calibration uses monotonic bounds and preserves sample units',
    () {
      final clock = ProbeClock();
      clock.add(1000000, 1003000, 500000);
      clock.add(1800000, 1800100, 1299900);
      expect(clock.elapsed(1900150), 1400000);
      expect(clock.boundUs, 1050);
      expect(clock.delta(1900150, 1930500), 30350);
    },
  );

  test('stale or incomparable clocks and untimed frames cannot pass', () {
    final clock = ProbeClock();
    expect(() => clock.elapsed(100), throwsStateError);
    expect(() => clock.add(300, 100, 2), throwsStateError);
    clock.add(1000, 2000, 500);
    expect(() => clock.add(90000, 90100, 500), throwsStateError);
    expect(() => clock.elapsed(100), throwsStateError);
    expect(() => clock.delta(1000, 900), throwsStateError);
    expect(() => clock.delta(1000, 1000), throwsStateError);
    expect(() => clock.delta(0, 60000001), throwsStateError);
  });
}
