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
}
