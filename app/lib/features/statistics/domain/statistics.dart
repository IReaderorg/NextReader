/// A session is specific to one chapter, civil day and reading mode.
/// elapsedMs is cumulative for this session identifier.
typedef ReadingSession = ({
  String sessionId,
  int bookId,
  int index,
  int day,
  int elapsedMs,
  double progress,
  bool listening,
});

typedef ReadingGoals = ({
  int dailyMinutes,
  int weeklyMinutes,
  int monthlyMinutes,
});

typedef ReadingDay = ({
  int day,
  int seconds,
  int listeningSeconds,
  int chapters,
  int books,
  int sessions,
});

/// Durations include narration. The listening fields are a subset of totals.
typedef ReadingStatistics = ({
  int today,
  int totalSeconds,
  int listeningSeconds,
  int todaySeconds,
  int weekSeconds,
  int monthSeconds,
  int chapters,
  int books,
  int words,
  int wordsPerMinute,
  int sessions,
  int activeDays,
  int currentStreak,
  int longestStreak,
  int? lastDay,
  ReadingGoals goals,
  List<ReadingDay> days,
});

abstract interface class StatisticsRepository {
  Future<ReadingStatistics> readingStatistics(int today);
  Future<bool> recordReading(ReadingSession session);
  Future<void> setReadingGoals(ReadingGoals goals);
  Future<void> clearReadingStatistics();
}

/// Calendar fields are intentional. Converting local midnight to a UTC instant
/// would shift the date in positive offsets and around daylight saving changes.
int readingDay(DateTime now) =>
    DateTime.utc(now.year, now.month, now.day).millisecondsSinceEpoch ~/
    Duration.millisecondsPerDay;

DateTime civilDate(int day) => DateTime.fromMillisecondsSinceEpoch(
  day * Duration.millisecondsPerDay,
  isUtc: true,
);

extension ReadingAverages on ReadingStatistics {
  int get visualReadingSeconds =>
      (totalSeconds - listeningSeconds).clamp(0, totalSeconds);
  int get averageDailySeconds =>
      activeDays == 0 ? 0 : totalSeconds ~/ activeDays;
  int get averageSessionSeconds => sessions == 0 ? 0 : totalSeconds ~/ sessions;
}

enum GoalPeriod implements Exception {
  daily(1440),
  weekly(10080),
  monthly(44640);

  const GoalPeriod(this.maximum);
  final int maximum;

  int minutes(ReadingGoals goals) => switch (this) {
    GoalPeriod.daily => goals.dailyMinutes,
    GoalPeriod.weekly => goals.weeklyMinutes,
    GoalPeriod.monthly => goals.monthlyMinutes,
  };

  int seconds(ReadingStatistics value) => switch (this) {
    GoalPeriod.daily => value.todaySeconds,
    GoalPeriod.weekly => value.weekSeconds,
    GoalPeriod.monthly => value.monthSeconds,
  };

  double? fraction(ReadingStatistics value) {
    final target = minutes(value.goals);
    return target == 0
        ? null
        : (seconds(value) / (target * 60)).clamp(0.0, 1.0);
  }

  int parse(String input) {
    final text = input.trim();
    if (text.isEmpty) return 0;
    var minutes = 0;
    for (final code in text.codeUnits) {
      final digit = switch (code) {
        >= 48 && <= 57 => code - 48,
        >= 0x0660 && <= 0x0669 => code - 0x0660,
        >= 0x06F0 && <= 0x06F9 => code - 0x06F0,
        _ => throw this,
      };
      minutes = minutes * 10 + digit;
      if (minutes > maximum) throw this;
    }
    return minutes;
  }
}

final class SaveReadingGoals {
  const SaveReadingGoals(this._repository);
  final StatisticsRepository _repository;

  Future<void> call({
    required String daily,
    required String weekly,
    required String monthly,
  }) async {
    final goals = (
      dailyMinutes: GoalPeriod.daily.parse(daily),
      weeklyMinutes: GoalPeriod.weekly.parse(weekly),
      monthlyMinutes: GoalPeriod.monthly.parse(monthly),
    );
    await _repository.setReadingGoals(goals);
  }
}
