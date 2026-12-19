import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library_diagnostics.dart';

import 'startup/clock.dart';
import 'startup/fixture.dart';

void main() {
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
