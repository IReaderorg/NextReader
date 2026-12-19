import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';

import 'statistics_fixture.dart';

void main() {
  test('day keys use local calendar fields through midnight, leap day and year end', () {
    expect(readingDay(DateTime(1970, 1, 1, 23, 59)), 0);
    expect(
      readingDay(DateTime(2024, 3, 1)) - readingDay(DateTime(2024, 2, 28)),
      2,
    );
    expect(
      readingDay(DateTime(2025, 1, 1)) -
          readingDay(DateTime(2024, 12, 31, 23, 59)),
      1,
    );
    expect(
      civilDate(readingDay(DateTime(2024, 2, 29, 22))),
      DateTime.utc(2024, 2, 29),
    );
  });

  test(
    'all three limits validate before a single atomic goal change',
    () async {
      final store = StatisticsFixture();
      final save = SaveReadingGoals(store);
      await save(daily: '۱۴۴۰', weekly: '١٠٠٨٠', monthly: '44640');
      expect(store.goals, (
        dailyMinutes: 1440,
        weeklyMinutes: 10080,
        monthlyMinutes: 44640,
      ));
      for (final invalid in ['1441', '-1', '2.5', '1e3', 'invalid']) {
        await expectLater(
          save(daily: invalid, weekly: '0', monthly: '0'),
          throwsA(GoalPeriod.daily),
        );
      }
      await expectLater(
        save(daily: '1', weekly: '10081', monthly: '0'),
        throwsA(GoalPeriod.weekly),
      );
      await expectLater(
        save(daily: '1', weekly: '0', monthly: '44641'),
        throwsA(GoalPeriod.monthly),
      );
      expect(store.saves, 1);
      await save(daily: '', weekly: '0', monthly: ' 30 ');
      expect(store.goals, (
        dailyMinutes: 0,
        weeklyMinutes: 0,
        monthlyMinutes: 30,
      ));
    },
  );

  test('goals include listening once and use the independent week and month counters', () async {
    final store = StatisticsFixture()
      ..goals = (dailyMinutes: 20, weeklyMinutes: 120, monthlyMinutes: 0);
    final value = await store.readingStatistics(20000);
    expect(GoalPeriod.daily.fraction(value), 1);
    expect(GoalPeriod.weekly.fraction(value), .5);
    expect(GoalPeriod.monthly.fraction(value), isNull);
    expect(value.insights!.visualSeconds, 4500);
    expect(value.insights!.averageDailySeconds, 1800);
    expect(value.insights!.averageSessionSeconds, 900);
  });
}
