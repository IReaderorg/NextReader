import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import 'reader_controls.dart' show savePreference;

class LeaderboardRefreshTile extends StatelessWidget {
  const LeaderboardRefreshTile({
    super.key,
    required this.settings,
    required this.donations,
  });

  final ReadingPreferences settings;
  final bool donations;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return SwitchListTile.adaptive(
      secondary: const Icon(Icons.autorenew_rounded),
      title: Text(
        donations ? s.leaderboardRefreshDonations : s.leaderboardRefreshReading,
      ),
      subtitle: Text(s.leaderboardRefreshHint),
      value: donations
          ? settings.donationLeaderboardRefresh
          : settings.leaderboardRefresh,
      onChanged: settings.savingLeaderboardRefresh
          ? null
          : (value) => savePreference(
              context,
              () =>
                  settings.saveLeaderboardRefresh(value, donations: donations),
            ),
    );
  }
}
