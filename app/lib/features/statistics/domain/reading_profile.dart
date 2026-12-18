import 'achievements.dart';
import 'statistics.dart';

/// Pure-Dart local Reader Profile & Reading Buddy summary derived from
/// [ReadingStatistics], with zero external network dependencies.
final class ReadingProfile {
  const ReadingProfile({
    required this.level,
    required this.rankTitle,
    required this.xp,
    required this.nextLevelXp,
    required this.levelProgress,
    required this.unlockedBadges,
    required this.totalBadges,
    required this.buddyMessage,
    required this.visualSeconds,
    required this.listeningSeconds,
  });

  final int level;
  final String rankTitle;
  final int xp;
  final int nextLevelXp;
  final double levelProgress;
  final int unlockedBadges;
  final int totalBadges;
  final String buddyMessage;
  final int visualSeconds;
  final int listeningSeconds;

  double get visualShare {
    final total = visualSeconds + listeningSeconds;
    if (total <= 0) return 1.0;
    return (visualSeconds / total).clamp(0.0, 1.0);
  }

  double get listeningShare {
    final total = visualSeconds + listeningSeconds;
    if (total <= 0) return 0.0;
    return (listeningSeconds / total).clamp(0.0, 1.0);
  }

  String formatShareSummary(ReadingStatistics stats) {
    final minutes = stats.totalSeconds ~/ 60;
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    final duration = hours > 0 ? '${hours}h ${rest}m' : '${rest}m';
    return [
      'NextReader Profile · Level $level $rankTitle',
      'XP: $xp · Badges: $unlockedBadges/$totalBadges',
      'Chapters read: ${stats.chapters} · Books: ${stats.books}',
      'Total reading time: $duration · Current streak: ${stats.currentStreak} days',
    ].join('\n');
  }
}

const _tiers = <({int level, int minXp, int maxXp, String title})>[
  (level: 1, minXp: 0, maxXp: 200, title: 'Apprentice Reader'),
  (level: 2, minXp: 200, maxXp: 600, title: 'Page Seeker'),
  (level: 3, minXp: 600, maxXp: 1500, title: 'Chapter Scholar'),
  (level: 4, minXp: 1500, maxXp: 3500, title: 'Library Archivist'),
  (level: 5, minXp: 3500, maxXp: 3500, title: 'Grand Chronicler'),
];

ReadingProfile buildReadingProfile(ReadingStatistics stats) {
  final badges = evaluateBadges(stats);
  final unlocked = badges.where((b) => b.unlocked).length;
  final xp =
      (stats.chapters * 10) +
      ((stats.totalSeconds ~/ 60) * 2) +
      (unlocked * 50);

  var tier = _tiers.first;
  for (final candidate in _tiers) {
    if (xp >= candidate.minXp) tier = candidate;
  }

  final progress = tier.maxXp <= tier.minXp
      ? 1.0
      : ((xp - tier.minXp) / (tier.maxXp - tier.minXp)).clamp(0.0, 1.0);

  final dailyGoalSeconds = stats.goals.dailyMinutes * 60;
  final remainingMinutes = ((dailyGoalSeconds - stats.todaySeconds) / 60)
      .ceil();
  final String message;
  if (dailyGoalSeconds > 0 && stats.todaySeconds >= dailyGoalSeconds) {
    message = stats.currentStreak > 1
        ? '${stats.currentStreak}-day streak active! You hit today’s reading goal.'
        : 'Daily goal reached! Great momentum today.';
  } else if (dailyGoalSeconds > 0 && stats.todaySeconds > 0) {
    message =
        'Nice start today — $remainingMinutes min left to reach your ${stats.goals.dailyMinutes}m daily goal.';
  } else if (stats.currentStreak > 0) {
    message =
        'Keep your ${stats.currentStreak}-day streak alive with a short chapter today.';
  } else {
    message = 'Ready for a new chapter? Open any book to start building your reading streak.';
  }

  final listening = stats.listeningSeconds.clamp(0, stats.totalSeconds);
  final visual = (stats.totalSeconds - listening).clamp(0, stats.totalSeconds);

  return ReadingProfile(
    level: tier.level,
    rankTitle: tier.title,
    xp: xp,
    nextLevelXp: tier.maxXp,
    levelProgress: progress,
    unlockedBadges: unlocked,
    totalBadges: badges.length,
    buddyMessage: message,
    visualSeconds: visual,
    listeningSeconds: listening,
  );
}
