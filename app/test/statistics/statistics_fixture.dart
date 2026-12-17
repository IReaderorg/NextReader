import 'package:nextreader/features/statistics/domain/statistics.dart';

class StatisticsFixture implements StatisticsRepository {
  var goals = (dailyMinutes: 0, weeklyMinutes: 0, monthlyMinutes: 0);
  int saves = 0;
  int resets = 0;
  int loads = 0;
  bool failLoad = false;
  bool failSave = false;
  bool failReset = false;
  bool empty = false;

  @override
  Future<void> clearReadingStatistics() async {
    if (failReset) throw StateError('private');
    resets++;
    empty = true;
  }

  @override
  Future<void> setReadingGoals(ReadingGoals value) async {
    if (failSave) throw StateError('private');
    saves++;
    goals = value;
  }

  @override
  Future<bool> recordReading(ReadingSession session) async => true;

  @override
  Future<ReadingStatistics> readingStatistics(int today) async {
    loads++;
    if (failLoad) throw StateError('private');
    int n(int value) => empty ? 0 : value;
    ReadingDay day(int index) {
      final active = index >= 362;
      return (
        day: today - 364 + index,
        seconds: n(active ? 1800 : 0),
        listeningSeconds: n(active ? 300 : 0),
        chapters: n(active ? 2 : 0),
        books: n(index == 364 ? 1 : 0),
        sessions: n(active ? 2 : 0),
      );
    }

    return (
      today: today,
      totalSeconds: n(5400),
      listeningSeconds: n(900),
      todaySeconds: n(1800),
      weekSeconds: n(3600),
      monthSeconds: n(5400),
      chapters: n(6),
      books: n(1),
      words: n(9000),
      wordsPerMinute: n(120),
      sessions: n(6),
      activeDays: n(3),
      currentStreak: n(3),
      longestStreak: n(3),
      lastDay: empty ? null : today,
      goals: goals,
      days: List.generate(365, day),
    );
  }
}
