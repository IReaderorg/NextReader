part of 'app_strings.dart';

extension HallProfileStrings on AppStrings {
  String get hallLegend => _text(
    'hallProfile.legend',
    '👑 Legend',
  );
  String get hallDiamond => _text(
    'hallProfile.diamond',
    '💎 Diamond',
  );
  String get hallPlatinum => _text(
    'hallProfile.platinum',
    '💠 Platinum',
  );
  String get hallGold => _text(
    'hallProfile.gold',
    '🥇 Gold',
  );
  String get hallSilver => _text(
    'hallProfile.silver',
    '🥈 Silver',
  );
  String get hallBronze => _text(
    'hallProfile.bronze',
    '🥉 Bronze',
  );
  String get hallRank => _text(
    'hallProfile.rank',
    'Rank',
  );
  String get hallTime => _text(
    'hallProfile.time',
    'Reading time',
  );
  String get hallFinished => _text(
    'hallProfile.finished',
    'Books completed',
  );
  String get hallMinutes => _text(
    'hallProfile.minutes',
    'Total minutes',
  );
  String hallDuration(int minutes) => _text(
    'hallProfile.duration',
    '{0}h {1}m',
    [formatNumber(minutes ~/ 60), formatNumber(minutes % 60)],
  );
  String hallXp(int xp, int goal) => _text(
    'hallProfile.xp',
    '{0} / {1} XP',
    [formatNumber(xp), formatNumber(goal)],
  );
}
