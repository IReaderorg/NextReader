import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';

void statisticsTests() {
  testWidgets(
    'active reading checkpoints are idempotent across launches, reset preserves goals and book',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('nextreader-activity-');
      addTearDown(() => dir.delete(recursive: true));
      final file = '${dir.path}/collection.sqlite3';
      final library = NativeLibrary(database: file);
      addTearDown(library.releaseIdleConnections);
      final book = await library.saveBook('Sky', 'Iris', [
        (title: 'Snow', text: 'All this white sky.'),
      ]);
      const goals = (dailyMinutes: 10, weeklyMinutes: 130, monthlyMinutes: 660);
      await library.setReadingGoals(goals);
      const day = 20025;
      final visit = (
        sessionId: 'synthetic-session-01',
        localHour: null,
        bookId: book.id,
        index: 0,
        day: day,
        elapsedMs: 70000,
        progress: 1.0,
        listening: false,
      );
      expect(await library.recordReading(visit), isTrue);
      final reopened = NativeLibrary(database: file);
      expect(await reopened.recordReading(visit), isFalse);
      final stats = await reopened.readingStatistics(day);
      expect(stats.totalSeconds, 70);
      expect(stats.days.last.chapters, 1);
      expect(stats.books, 1);
      expect(stats.currentStreak, 1);
      expect(stats.goals, goals);
      final profile = stats.insights!;
      expect(profile.xp, 112);
      expect(profile.rank, ReadingRank.apprentice);
      expect(profile.buddy, ReadingPrompt.minutesLeft);
      expect(profile.remainingMinutes, 9);
      expect(profile.unlockedBadges, 2);
      expect(profile.badges, hasLength(19));
      expect(
        {
          for (final badge in profile.badges.where((b) => b.unlocked))
            badge.id: badge.unit,
        },
        {'first_chapter': BadgeUnit.chapter, 'first_book': BadgeUnit.book},
      );
      await reopened.clearReadingStatistics();
      final cleared = await library.readingStatistics(day);
      expect(cleared.todaySeconds, 0);
      expect(cleared.goals, goals);
      expect(cleared.insights?.xp, 0);
      expect(cleared.insights?.buddy, ReadingPrompt.start);
      expect(cleared.insights?.unlockedBadges, 0);
      expect((await library.books()).single.id, book.id);
    },
  );
}
