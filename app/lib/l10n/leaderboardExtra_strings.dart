part of 'app_strings.dart';

extension LeaderboardExtraStrings on AppStrings {
  String get leaderboardRefreshReading => _text(
    'leaderboardExtra.refreshReading',
    'Refresh reading rankings automatically',
  );
  String get leaderboardRefreshDonations => _text(
    'leaderboardExtra.refreshDonations',
    'Refresh donation rankings automatically',
  );
  String get leaderboardRefreshHint => _text(
    'leaderboardExtra.refreshHint',
    'Read rankings from Supabase every 30 seconds while this leaderboard is visible. Your reading stats stay on this device unless you share them.',
  );
  String get leaderboardRefreshPaused => _text(
    'leaderboardExtra.refreshPaused',
    'Could not refresh rankings. Automatic refresh is paused.',
  );
  String get leaderboardExtraDonors =>
      _text('leaderboardExtra.donors', 'All donors');
  String get leaderboardExtraRank =>
      _text('leaderboardExtra.rank', 'Your donation rank');
  String get leaderboardExtraTotal =>
      _text('leaderboardExtra.total', 'Total donated');
  String get leaderboardExtraBadges =>
      _text('leaderboardExtra.badges', 'Badges owned');
  String get leaderboardExtraRarity =>
      _text('leaderboardExtra.rarity', 'Highest badge rarity');
  String get leaderboardExtraUnranked =>
      _text('leaderboardExtra.unranked', 'Your rank is unavailable.');
}
