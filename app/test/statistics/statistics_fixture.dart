import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/features/statistics/presentation/reading_hub.dart';

/// The narrow toolbar and badge strips scroll horizontally. Only the vertical
/// dashboard can reveal another lazy section.
Future<void> revealHub(
  WidgetTester tester,
  Finder target, {
  bool earlier = false,
}) async {
  final list = find.descendant(
    of: find.byType(ReadingHub),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.down,
    ),
  );
  await tester.scrollUntilVisible(
    target,
    earlier ? -300 : 300,
    scrollable: list,
  );
  await tester.pumpAndSettle();
}

/// Public snapshot fixture shared by Reading Hub and its quote integration.
/// The corresponding Rust thresholds are tested in the statistics domain.
const ReadingStatistics earnedProfile = (
  today: 20000,
  totalSeconds: 4200,
  listeningSeconds: 2100,
  todaySeconds: 1800,
  weekSeconds: 4200,
  monthSeconds: 4200,
  chapters: 28,
  books: 2,
  words: 62000,
  wordsPerMinute: 250,
  sessions: 9,
  activeDays: 4,
  currentStreak: 4,
  longestStreak: 4,
  lastDay: 20000,
  goals: (dailyMinutes: 30, weeklyMinutes: 120, monthlyMinutes: 600),
  days: <ReadingDay>[],
  insights: (
    level: 3,
    rank: ReadingRank.chapterScholar,
    xp: 720,
    levelCurrent: 120,
    levelTarget: 900,
    buddy: ReadingPrompt.goalStreak,
    remainingMinutes: 0,
    visualSeconds: 2100,
    listeningSeconds: 2100,
    visualPercent: 50,
    listeningPercent: 50,
    favoriteGenres: <String>[],
    favoriteGenreCounts: null,
    readingLevel: null,
    currentlyReading: null,
    averageDailySeconds: 1050,
    averageSessionSeconds: 466,
    unlockedBadges: 6,
    journey: null,
    badges: <ReadingBadge>[
      (
        id: 'first_chapter',
        unit: BadgeUnit.chapter,
        current: 1,
        target: 1,
        unlocked: true,
        xpReward: null,
      ),
      (
        id: 'page_turner',
        unit: BadgeUnit.chapter,
        current: 25,
        target: 25,
        unlocked: true,
        xpReward: null,
      ),
      (
        id: 'novel_devotee',
        unit: BadgeUnit.chapter,
        current: 28,
        target: 100,
        unlocked: false,
        xpReward: null,
      ),
      (
        id: 'streak_3',
        unit: BadgeUnit.day,
        current: 3,
        target: 3,
        unlocked: true,
        xpReward: null,
      ),
      (
        id: 'streak_7',
        unit: BadgeUnit.day,
        current: 4,
        target: 7,
        unlocked: false,
        xpReward: null,
      ),
      (
        id: 'hour_reader',
        unit: BadgeUnit.minute,
        current: 60,
        target: 60,
        unlocked: true,
        xpReward: null,
      ),
      (
        id: 'deep_diver',
        unit: BadgeUnit.minute,
        current: 70,
        target: 600,
        unlocked: false,
        xpReward: null,
      ),
      (
        id: 'audio_explorer',
        unit: BadgeUnit.minute,
        current: 30,
        target: 30,
        unlocked: true,
        xpReward: null,
      ),
      (
        id: 'wordsmith',
        unit: BadgeUnit.word,
        current: 50000,
        target: 50000,
        unlocked: true,
        xpReward: null,
      ),
    ],
  ),
);

ReadingInsights _active(ReadingJourney? journey) => (
  level: 2,
  rank: ReadingRank.pageSeeker,
  xp: 390,
  levelCurrent: 190,
  levelTarget: 400,
  buddy: ReadingPrompt.continueStreak,
  remainingMinutes: 0,
  visualSeconds: 4500,
  listeningSeconds: 900,
  visualPercent: 83,
  listeningPercent: 17,
  favoriteGenres: <String>[],
  favoriteGenreCounts: null,
  readingLevel: null,
  currentlyReading: null,
  averageDailySeconds: 1800,
  averageSessionSeconds: 900,
  unlockedBadges: 3,
  journey: journey,
  badges: <ReadingBadge>[
    (
      id: 'first_chapter',
      unit: BadgeUnit.chapter,
      current: 1,
      target: 1,
      unlocked: true,
      xpReward: null,
    ),
    (
      id: 'streak_3',
      unit: BadgeUnit.day,
      current: 3,
      target: 3,
      unlocked: true,
      xpReward: null,
    ),
    (
      id: 'hour_reader',
      unit: BadgeUnit.minute,
      current: 60,
      target: 60,
      unlocked: true,
      xpReward: null,
    ),
    if (journey != null)
      ...journey.accessories.values.where((item) => item.id != 'first_chapter'),
  ],
);

const ReadingInsights _empty = (
  level: 1,
  rank: ReadingRank.apprentice,
  xp: 0,
  levelCurrent: 0,
  levelTarget: 200,
  buddy: ReadingPrompt.start,
  remainingMinutes: 0,
  visualSeconds: 0,
  listeningSeconds: 0,
  visualPercent: 100,
  listeningPercent: 0,
  favoriteGenres: <String>[],
  favoriteGenreCounts: null,
  readingLevel: null,
  currentlyReading: null,
  averageDailySeconds: 0,
  averageSessionSeconds: 0,
  unlockedBadges: 0,
  journey: null,
  badges: <ReadingBadge>[
    (
      id: 'first_chapter',
      unit: BadgeUnit.chapter,
      current: 0,
      target: 1,
      unlocked: false,
      xpReward: null,
    ),
  ],
);

class StatisticsFixture implements StatisticsRepository {
  StatisticsFixture({this.snapshot, this.journey, this.fixedToday});
  final ReadingStatistics? snapshot;
  final ReadingJourney? journey;
  final int? fixedToday;
  bool legacy = false;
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
    if (snapshot case final stats?) return stats;
    final date = fixedToday ?? today;
    int n(int value) => empty ? 0 : value;
    ReadingDay day(int index) {
      final active = index >= 362;
      return (
        day: date - 364 + index,
        seconds: n(active ? 1800 : 0),
        listeningSeconds: n(active ? 300 : 0),
        chapters: n(active ? 2 : 0),
        books: n(index == 364 ? 1 : 0),
        sessions: n(active ? 2 : 0),
      );
    }

    return (
      today: date,
      totalSeconds: n(5400),
      listeningSeconds: n(900),
      todaySeconds: n(1800),
      weekSeconds: n(journey == null ? 3600 : 5400),
      monthSeconds: n(5400),
      chapters: n(6),
      books: n(1),
      words: n(9000),
      wordsPerMinute: n(120),
      sessions: n(6),
      activeDays: n(3),
      currentStreak: n(3),
      longestStreak: n(3),
      lastDay: empty ? null : date,
      goals: goals,
      days: List.generate(365, day),
      insights: legacy
          ? null
          : empty
          ? _empty
          : _active(journey),
    );
  }
}
