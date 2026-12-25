part of 'leaderboard_profile_page.dart';

class _DonationStanding extends StatelessWidget {
  const _DonationStanding(this.donor);

  final DonationLeaderboardEntry donor;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = colors.onTertiaryContainer;
    final badges = donor.badges;
    Widget total(String label, String value) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.labelLarge?.copyWith(color: ink)),
        Text(
          value,
          style: theme.textTheme.titleLarge?.copyWith(
            color: ink,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
    return Card.filled(
      key: const ValueKey('donation-standing'),
      margin: EdgeInsets.zero,
      color: colors.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.favorite_rounded, color: ink),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    s.leaderboardExtraRank,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (donor.rank > 0) ...[
                  const SizedBox(width: Space.sm),
                  Text(
                    s.communityRank(donor.rank),
                    style: theme.textTheme.titleLarge?.copyWith(color: ink),
                  ),
                ],
              ],
            ),
            if (donor.rank <= 0)
              Text(
                s.leaderboardExtraUnranked,
                style: theme.textTheme.bodyMedium?.copyWith(color: ink),
              ),
            const SizedBox(height: Space.md),
            Wrap(
              spacing: Space.xl,
              runSpacing: Space.sm,
              alignment: WrapAlignment.spaceBetween,
              children: [
                total(
                  s.leaderboardExtraTotal,
                  s.communityDollars(
                    donor.totalDonationAmount.toStringAsFixed(2),
                  ),
                ),
                total(
                  s.leaderboardExtraBadges,
                  s.formatNumber(donor.badgeCount),
                ),
              ],
            ),
            if (donor.highestBadgeRarity.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(
                s.communityPair(
                  s.leaderboardExtraRarity,
                  donor.highestBadgeRarity,
                ),
                style: theme.textTheme.bodyMedium?.copyWith(color: ink),
              ),
            ],
            if (badges != null && badges.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              ListTile(
                key: const ValueKey('donation-badges'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.workspace_premium_outlined),
                textColor: ink,
                iconColor: ink,
                title: Text(s.badges),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => sheet<void>(context, _DonorBadges(badges)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DonorBadges extends StatelessWidget {
  const _DonorBadges(this.badges);

  final List<DonorBadgeInfo> badges;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .65,
      ),
      child: ListView.builder(
        shrinkWrap: true,
        padding: Space.sheet,
        itemCount: badges.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) return SectionHeader(s.badges, count: badges.length);
          final badge = badges[index - 1];
          final earned = badge.earnedAt.isEmpty
              ? ''
              : _calendarDate(context, badge.earnedAt);
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.workspace_premium_outlined),
            title: Text(badge.badgeName),
            subtitle: Text(
              badge.badgeRarity.isEmpty
                  ? earned
                  : earned.isEmpty
                  ? badge.badgeRarity
                  : s.communityPair(badge.badgeRarity, earned),
            ),
            trailing: Text(s.communityDollars(badge.price.toStringAsFixed(2))),
          );
        },
      ),
    );
  }
}
