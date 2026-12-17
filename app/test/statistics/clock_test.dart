import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/statistics/domain/reading_clock.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';

class _Store implements StatisticsRepository {
  final visits = <ReadingSession>[];
  @override
  Future<bool> recordReading(ReadingSession session) async {
    visits.add(session);
    return true;
  }

  @override
  Future<void> clearReadingStatistics() async {
    visits.clear();
  }

  @override
  Future<ReadingStatistics> readingStatistics(int today) =>
      throw UnimplementedError();
  @override
  Future<void> setReadingGoals(ReadingGoals goals) =>
      throw UnimplementedError();
}

void main() {
  test('only active time is counted, narration preempts reading, and private intervals cannot leak into a later checkpoint', () async {
    final store = _Store();
    var ms = 0;
    final clock = ReadingClock(
      store,
      milliseconds: () => ms,
      now: () => DateTime(2026, 1, 5).add(Duration(milliseconds: ms)),
    );
    const chapter = (bookId: 7, index: 2);
    clock.show(chapter, 0.2);
    ms = 10000;
    await clock.checkpoint();
    clock.progress(.82);
    ms = 15000;
    clock.listen(chapter, .6);
    ms = 30000;
    clock.listen(null, 0);
    ms = 32000;
    clock.configure(enabled: true, foreground: false);
    await clock.checkpoint();
    expect(store.visits.map((v) => v.elapsedMs), [10000, 15000, 15000]);
    expect(store.visits.first.sessionId, store.visits[1].sessionId);
    expect(store.visits[1].progress, .82);
    expect(store.visits.last.listening, isTrue);
    ms = 100000;
    clock.configure(enabled: false, foreground: true);
    clock.show((bookId: 1, index: 4), .9);
    ms = 200000;
    await clock.checkpoint();
    expect(store.visits, hasLength(3));
    clock.configure(enabled: true, foreground: true);
    ms = 208000;
    await clock.checkpoint();
    expect(store.visits.last.elapsedMs, 8000);
    final id = store.visits.last.sessionId;
    await clock.clearReadingStatistics();
    ms = 216000;
    await clock.checkpoint();
    expect(store.visits.single.sessionId, isNot(id));
    expect(store.visits.single.elapsedMs, 8000);
    await clock.close();
  });
}
