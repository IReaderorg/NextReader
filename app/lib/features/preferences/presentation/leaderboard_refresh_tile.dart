import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final enabled = donations
        ? settings.donationLeaderboardRefresh
        : settings.leaderboardRefresh;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .35)),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: SwitchListTile.adaptive(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: Space.md,
            vertical: Space.xs,
          ),
          secondary: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: enabled
                  ? colors.primaryContainer.withValues(alpha: dark ? .55 : .85)
                  : colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.autorenew_rounded,
              size: 20,
              color: enabled
                  ? colors.onPrimaryContainer
                  : colors.onSurfaceVariant,
            ),
          ),
          title: Text(
            donations
                ? s.leaderboardRefreshDonations
                : s.leaderboardRefreshReading,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            s.leaderboardRefreshHint,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          value: enabled,
          onChanged: settings.savingLeaderboardRefresh
              ? null
              : (value) => savePreference(
                  context,
                  () => settings.saveLeaderboardRefresh(
                    value,
                    donations: donations,
                  ),
                ),
        ),
      ),
    );
  }
}
