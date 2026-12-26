import '../../../shared/domain/numbers.dart';
import 'reading_profile.dart';

export 'reading_profile.dart';

/// A session is specific to one chapter, civil day and reading mode.
/// elapsedMs is cumulative for this session identifier.
typedef ReadingSession = ({
  String sessionId,
  int? localHour,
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
  ReadingInsights? insights,
});

/// Durations for sessions that began in this local hour. An unknown
/// start time is kept separate from midnight for older imported sessions.
typedef ReadingHour = ({
  int? localHour,
  int sessions,
  int readingMs,
  int listeningMs,
});

typedef ReadingResetPlan = ({
  int sessions,
  int activeDays,
  int seconds,
  String revision,
});

abstract interface class DetailedReadingStats {
  Future<List<ReadingHour>?> readingHours(int day);
  Future<ReadingResetPlan?> reviewReset();
  Future<bool> applyReset(String revision);
}

abstract interface class StatisticsRepository {
  Future<ReadingStatistics> readingStatistics(int today);
  Future<bool> recordReading(ReadingSession session);
  Future<void> setReadingGoals(ReadingGoals goals);
  Future<void> clearReadingStatistics();
}

/// Return false on a concurrent goal edit. Storage failures remain errors.
abstract interface class ReviewedReadingGoals {
  Future<bool> replaceReadingGoals(ReadingGoals expected, ReadingGoals goals);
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
    final minutes = positiveInteger(text, allowZero: true);
    if (minutes == null || minutes > maximum) throw this;
    return minutes;
  }
}

final class SaveReadingGoals {
  const SaveReadingGoals(this._repository);
  final StatisticsRepository _repository;

  ReadingGoals _parse(String daily, String weekly, String monthly) => (
    dailyMinutes: GoalPeriod.daily.parse(daily),
    weeklyMinutes: GoalPeriod.weekly.parse(weekly),
    monthlyMinutes: GoalPeriod.monthly.parse(monthly),
  );

  Future<void> call({
    required String daily,
    required String weekly,
    required String monthly,
  }) async {
    await _repository.setReadingGoals(_parse(daily, weekly, monthly));
  }

  /// The editor has just compared [expected] with its reviewed snapshot.
  /// Legacy repositories retain that guard. Never retry a failed comparison
  /// through the unconditional write.
  Future<bool> replace({
    required ReadingGoals expected,
    required String daily,
    required String weekly,
    required String monthly,
  }) async {
    if (_repository case final ReviewedReadingGoals writer) {
      return writer.replaceReadingGoals(
        expected,
        _parse(daily, weekly, monthly),
      );
    }
    await call(daily: daily, weekly: weekly, monthly: monthly);
    return true;
  }
}
