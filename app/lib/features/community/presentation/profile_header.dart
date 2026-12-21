part of 'leaderboard_profile_page.dart';

String _levelTitle(AppStrings s, int level) => switch (level) {
  <= 2 => s.communityNovice,
  <= 5 => s.communityCurious,
  <= 8 => s.communityAvid,
  <= 11 => s.communityBookworm,
  <= 14 => s.communityMaster,
  <= 17 => s.communityLegend,
  _ => s.communityDeity,
};

class _ProfileHeader extends StatefulWidget {
  const _ProfileHeader({
    super.key,
    required this.profile,
    required this.repository,
    required this.edit,
    required this.claim,
    required this.wallet,
  });

  final CloudProfile profile;
  final CommunityRepository repository;
  final VoidCallback? edit;
  final VoidCallback? claim;
  final VoidCallback? wallet;

  @override
  State<_ProfileHeader> createState() => _ProfileHeaderState();
}

class _ProfileHeaderState extends State<_ProfileHeader> {
  late final Future<ProfileSummary>? _summary = switch (widget.repository) {
    ProfileActivity activity => activity.localSummary(widget.profile, readingDay(DateTime.now())),
    _ => null,
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<ProfileSummary>(
    future: _summary,
    builder: (context, snapshot) {
      final local = snapshot.data;
      final profile = widget.profile;
      final s = context.l10n;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final level = local?.level ?? profile.level;
      final name = s.accountName(profile);
      final equipped = switch (profile.activeTitleId) {
        'title_bookworm' => s.communityBookworm,
        'title_night_owl' => s.communityNightOwl,
        'title_speed_reader' => s.communitySpeedReader,
        'title_literary_legend' => s.communityLegend,
        'title_reading_deity' => s.communityDeity,
        'title_streak_master' => s.communityStreakMaster,
        'title_chapter_hunter' => s.communityChapterHunter,
        'title_genre_explorer' => s.communityGenreExplorer,
        _ => profile.activeTitleName,
      };
      final date = DateTime.tryParse(profile.createdAt);
      final ink = colors.onPrimary;
      Widget pill(IconData icon, String label, {VoidCallback? action}) => Material(
        borderRadius: BorderRadius.circular(32),
        color: ink.withValues(alpha: .13),
        child: InkWell(
          onTap: action,
          borderRadius: BorderRadius.circular(32),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 18, color: ink),
              const SizedBox(width: Space.xs),
              Flexible(child: Text(label, style: TextStyle(color: ink, fontWeight: FontWeight.w600))),
            ]),
          ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: colors.primary,
            borderRadius: Space.card,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.lg, horizontal: Space.md),
              child: DefaultTextStyle(
                style: theme.textTheme.bodyMedium!.copyWith(color: ink),
                textAlign: TextAlign.center,
                child: Column(children: [
                  _ProfileAvatar(profile: profile, repository: widget.repository),
                  Text(s.communityLevelShort(s.formatNumber(level))),
                  const SizedBox(height: Space.sm),
                  Text(name, style: theme.textTheme.headlineSmall?.copyWith(
                    color: ink, fontWeight: FontWeight.bold,
                  )),
                  Text(local == null ? s.accountLevel(profile) : _levelTitle(s, level)),
                  if (equipped.isNotEmpty) ...[
                    const SizedBox(height: Space.sm),
                    Semantics(
                      label: s.titleEquipped,
                      child: pill(Icons.workspace_premium_outlined, equipped, action: widget.wallet),
                    ),
                  ],
                  if (profile.email.isNotEmpty && profile.email != name)
                    Text(profile.email, style: theme.textTheme.bodySmall?.copyWith(color: ink)),
                  if (profile.bio.isNotEmpty) ...[
                    const SizedBox(height: Space.sm),
                    Text(profile.bio),
                  ],
                  TextButton.icon(
                    onPressed: widget.edit,
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    style: TextButton.styleFrom(foregroundColor: ink),
                    label: Text(s.communityEditProfile),
                  ),
                  if (date != null) Text(s.communityJoined(
                    MaterialLocalizations.of(context).formatMonthYear(date.toLocal()),
                  )),
                  const SizedBox(height: Space.md),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: Space.sm,
                    runSpacing: Space.sm,
                    children: [
                      pill(Icons.diamond_outlined, s.communityStones(profile.spiritStones),
                          action: widget.wallet),
                      pill(Icons.local_fire_department, s.communityStreak(profile.checkinStreak)),
                      pill(Icons.emoji_events_outlined, s.leaderboard,
                          action: () => showCommunityLeaderboardPage(context, repository: widget.repository)),
                      if (profile.isSupporter) pill(Icons.favorite, s.communitySupporter),
                      if (profile.isAdmin) pill(Icons.verified_user, s.communityAdmin),
                    ],
                  ),
                ]),
              ),
            ),
          ),
          if (widget.repository case final DiscordSharing sharing)
            Wrap(
              spacing: Space.sm,
              children: [
                if (level > 0)
                  TextButton.icon(
                    icon: const Icon(Icons.share_outlined),
                    label: Text(s.discordActivityLevel),
                    onPressed: () => shareDiscordActivity(
                      context, sharing: sharing, kind: 'level', username: profile.username,
                      title: _levelTitle(s, level), number: level,
                    ),
                  ),
                if (local != null && local.streak > 0)
                  TextButton.icon(
                    icon: const Icon(Icons.local_fire_department_outlined),
                    label: Text(s.discordActivityStreak),
                    onPressed: () => shareDiscordActivity(
                      context, sharing: sharing, kind: 'streak', username: profile.username,
                      number: local.streak,
                    ),
                  ),
              ],
            ),
          if (local != null) ...[
            const SizedBox(height: Space.md),
            Card.filled(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.md),
                child: LayoutBuilder(builder: (context, constraints) {
                  final cols = constraints.maxWidth < MediaQuery.textScalerOf(context).scale(280) ? 2 : 4;
                  return Wrap(runSpacing: Space.md, children: [
                    for (final (icon, value, label) in [
                      (Icons.schedule, s.insightHours(local.hours), s.time),
                      (Icons.auto_stories_outlined, s.formatNumber(local.books), s.books),
                      (Icons.local_fire_department, s.formatNumber(local.streak), s.dayStreak),
                      (Icons.menu_book_rounded, s.formatNumber(local.chapters), s.chapters),
                    ])
                      SizedBox(
                        width: constraints.maxWidth / cols,
                        child: Column(children: [
                          Icon(icon, color: colors.primary, size: 20),
                          Text(value, style: theme.textTheme.titleMedium),
                          Text(label, style: theme.textTheme.labelMedium, textAlign: TextAlign.center),
                        ]),
                      ),
                  ]);
                }),
              ),
            ),
          ],
          const SizedBox(height: Space.md),
          Card.filled(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Text(s.communityLevelShort(s.formatNumber(level)), style: theme.textTheme.titleMedium),
                    Text(s.communityXp(local?.xp ?? profile.xp)),
                  ],
                ),
                if (local != null) ...[
                  const SizedBox(height: Space.sm),
                  LinearProgressIndicator(
                    value: local.progress,
                    minHeight: 9,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  if (level < 20) ...[
                    const SizedBox(height: Space.sm),
                    Text(s.communityNextLevel(s.formatNumber(level + 1)), style: theme.textTheme.labelMedium),
                  ],
                ],
              ]),
            ),
          ),
          const SizedBox(height: Space.md),
          Card.filled(
            margin: EdgeInsets.zero,
            color: colors.tertiaryContainer,
            child: ListTile(
              leading: const Icon(Icons.local_fire_department),
              title: Text(s.communityDailyReward),
              subtitle: Text(profile.lastCheckinDate.isEmpty
                  ? s.communityStreak(profile.checkinStreak)
                  : s.communityPair(
                      s.communityStreak(profile.checkinStreak),
                      s.communityLastClaim(_calendarDate(context, profile.lastCheckinDate)),
                    )),
              trailing: FilledButton(onPressed: widget.claim, child: Text(s.communityCheckIn)),
            ),
          ),
          const SizedBox(height: Space.md),
        ],
      );
    },
  );
}

class _AchievementsStrip extends StatelessWidget {
  const _AchievementsStrip({required this.items, required this.username, required this.repository});
  final List<RemoteAchievementItem> items;
  final String username;
  final CommunityRepository repository;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    return SizedBox(
      height: 118 + MediaQuery.textScalerOf(context).scale(38),
      child: ListView.separated(
        padding: const EdgeInsets.all(Space.md),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: Space.md),
        itemBuilder: (_, index) {
          final item = items[index];
          final detail = s.communityProgress(item.progress, item.threshold, item.tier, item.rewardXp);
          return SizedBox(
            width: 88,
            child: InkWell(
              onTap: () async {
                final share = await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  scrollable: true,
                  title: Text(item.name),
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [Text(item.description), Text(detail), Text(s.communityStones(item.rewardStones))],
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(dialog), child: Text(s.close)),
                    if (item.isCompleted && repository is DiscordSharing)
                      TextButton.icon(
                        onPressed: () => Navigator.pop(dialog, true),
                        icon: const Icon(Icons.share_outlined),
                        label: Text(s.discordActivityAchievement),
                      ),
                  ],
                ),
                );
                if (share == true && context.mounted && repository is DiscordSharing) {
                  await shareDiscordActivity(
                    context, sharing: repository as DiscordSharing, kind: 'achievement',
                    username: username, title: item.name, detail: item.tier,
                  );
                }
              },
              child: Column(children: [
                CircleAvatar(
                  radius: 28,
                  backgroundColor: item.isCompleted ? colors.primaryContainer : colors.surface,
                  child: item.icon.isEmpty
                      ? Icon(item.isCompleted ? Icons.verified_rounded : Icons.emoji_events_outlined)
                      : Text(item.icon, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(height: Space.sm),
                Expanded(child: Text(item.name, style: theme.textTheme.labelMedium,
                    textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis)),
                LinearProgressIndicator(
                  value: item.isCompleted ? 1 : item.threshold > 0
                      ? (item.progress / item.threshold).clamp(0.0, 1.0).toDouble() : 0,
                  semanticsLabel: detail,
                ),
              ]),
            ),
          );
        },
      ),
    );
  }
}
