import 'statistics.dart';

final class ReadingBadge {
  const ReadingBadge({
    required this.id,
    required this.title,
    required this.description,
    required this.current,
    required this.target,
    required this.unit,
  });

  final String id;
  final String title;
  final String description;
  final int current;
  final int target;
  final String unit;

  bool get unlocked => current >= target;
  double get progress => target <= 0 ? 1.0 : (current / target).clamp(0.0, 1.0);
  int get clampedCurrent => current.clamp(0, target);
}

/// Computes IReader-style reading milestone badges from local statistics.
List<ReadingBadge> evaluateBadges(ReadingStatistics stats) {
  final totalMinutes = stats.totalSeconds ~/ 60;
  final listenMinutes = stats.listeningSeconds ~/ 60;
  return [
    ReadingBadge(
      id: 'first_chapter',
      title: 'First Chapter',
      description: 'Finish your first chapter',
      current: stats.chapters,
      target: 1,
      unit: 'ch',
    ),
    ReadingBadge(
      id: 'page_turner',
      title: 'Page Turner',
      description: 'Complete 25 chapters',
      current: stats.chapters,
      target: 25,
      unit: 'ch',
    ),
    ReadingBadge(
      id: 'novel_devotee',
      title: 'Novel Devotee',
      description: 'Complete 100 chapters',
      current: stats.chapters,
      target: 100,
      unit: 'ch',
    ),
    ReadingBadge(
      id: 'streak_3',
      title: 'Streak Starter',
      description: 'Read 3 days in a row',
      current: stats.longestStreak,
      target: 3,
      unit: 'd',
    ),
    ReadingBadge(
      id: 'streak_7',
      title: 'Weekly Habit',
      description: 'Reach a 7-day reading streak',
      current: stats.longestStreak,
      target: 7,
      unit: 'd',
    ),
    ReadingBadge(
      id: 'hour_reader',
      title: 'First Hour',
      description: 'Spend 60 minutes reading',
      current: totalMinutes,
      target: 60,
      unit: 'm',
    ),
    ReadingBadge(
      id: 'deep_diver',
      title: 'Deep Diver',
      description: 'Spend 10 hours reading',
      current: totalMinutes,
      target: 600,
      unit: 'm',
    ),
    ReadingBadge(
      id: 'audio_explorer',
      title: 'Audio Explorer',
      description: 'Listen for 30 minutes with TTS',
      current: listenMinutes,
      target: 30,
      unit: 'm',
    ),
    ReadingBadge(
      id: 'wordsmith',
      title: 'Wordsmith',
      description: 'Read 50,000 words',
      current: stats.words,
      target: 50000,
      unit: 'w',
    ),
  ];
}
