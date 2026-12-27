part of 'leaderboard_profile_page.dart';

typedef _VerifyReader = Future<void> Function(bool Function() current);

class _ProfileHeader extends StatefulWidget {
  const _ProfileHeader({
    super.key,
    required this.profile,
    required this.repository,
    required this.verify,
    required this.edit,
    required this.claim,
    required this.wallet,
    required this.social,
  });

  final CloudProfile profile;
  final CommunityRepository repository;
  final _VerifyReader verify;
  final VoidCallback? edit;
  final VoidCallback? claim;
  final VoidCallback? wallet;
  final ProfileSocial? social;

  @override
  State<_ProfileHeader> createState() => _ProfileHeaderState();
}

class _ProfileHeaderState extends State<_ProfileHeader>
    with WidgetsBindingObserver {
  int _revision = 0;
  bool _requested = false;
  bool _visible = false;
  bool _private = false;
  LeaderboardEntry? _rank;
  int? _online;
  int? _session;
  bool _showEmail = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final incognito = ReadingScope.maybeOf(context)?.incognito == true;
    _private = incognito || security?.sealed == true;
    if (incognito ||
        security?.sealed == true ||
        _session != security?.coverSession ||
        ModalRoute.isCurrentOf(context) != true) {
      _showEmail = false;
    }
    if (_session != security?.coverSession || _private) {
      _revision++;
      _rank = null;
      _online = null;
      _session = security?.coverSession;
    }
    _visible =
        ModalRoute.isCurrentOf(context) == true &&
        TickerMode.valuesOf(context).enabled &&
        security?.sealed != true &&
        !incognito;
    if (!_visible) _revision++;
    _requestStanding();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _requestStanding();
    } else {
      _revision++;
    }
  }

  void _requestStanding() {
    final Object repository = widget.repository;
    final id = widget.profile.id;
    if (_requested ||
        !_visible ||
        repository is! ProfileStanding ||
        id.isEmpty ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _requested = true;
    final revision = _revision;
    bool active() =>
        mounted &&
        _visible &&
        _revision == revision &&
        widget.profile.id == id &&
        identical(repository, widget.repository);
    Future<void> loadRank() async {
      try {
        final rank = await repository.ownRank(id);
        if (active() && rank != null && rank.userId == id && rank.rank > 0) {
          await widget.verify(active);
          if (active()) setState(() => _rank = rank);
        }
      } catch (_) {
        // Keep the leaderboard link even if this reader is unranked.
      }
    }

    Future<void> loadPresence() async {
      try {
        final count = await repository.discordOnline();
        if (active() && count != null && count >= 0) {
          setState(() => _online = count);
        }
      } catch (_) {
        // The Discord link below still works without public widget data.
      }
    }

    unawaited(loadRank());
    unawaited(loadPresence());
  }

  late final Future<ProfileSummary>? _summary = switch (widget.repository) {
    ProfileActivity activity => activity.localSummary(
      widget.profile,
      readingDay(DateTime.now()),
    ),
    _ => null,
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<ProfileSummary>(
    future: _private ? null : _summary,
    builder: (context, snapshot) {
      final local = _private ? null : snapshot.data;
      final profile = widget.profile;
      final s = context.l10n;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final level = local?.level ?? profile.level;
      final account = s.accountName(profile);
      final name = account == profile.email ? s.communityReader : account;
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
      final rank = _rank;
      String socialCount(int value) => value >= 1000
          ? s.profileCountLimit(s.formatNumber(value))
          : s.formatNumber(value);
      Widget pill(IconData icon, String label, {VoidCallback? action}) =>
          Material(
            borderRadius: BorderRadius.circular(32),
            color: ink.withValues(alpha: .13),
            child: InkWell(
              onTap: action,
              borderRadius: BorderRadius.circular(32),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.sm,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 18, color: ink),
                    const SizedBox(width: Space.xs),
                    Flexible(
                      child: Text(
                        label,
                        style: TextStyle(
                          color: ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: colors.primary,
            child: _ProfileImage(
              profile: profile,
              repository: widget.repository,
              verify: widget.verify,
              foreground: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: Space.lg,
                  horizontal: Space.md,
                ),
                child: DefaultTextStyle(
                  style: theme.textTheme.bodyMedium!.copyWith(color: ink),
                  textAlign: TextAlign.center,
                  child: Column(
                    children: [
                      _ProfileImage(
                        profile: profile,
                        repository: widget.repository,
                        verify: widget.verify,
                      ),
                      Text(s.communityLevelShort(s.formatNumber(level))),
                      const SizedBox(height: Space.sm),
                      Text(
                        name,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          color: ink,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        local == null
                            ? s.accountLevel(profile)
                            : s.readerLevelTitle(level),
                      ),
                      if (equipped.isNotEmpty) ...[
                        const SizedBox(height: Space.sm),
                        Semantics(
                          label: s.titleEquipped,
                          child: pill(
                            Icons.workspace_premium_outlined,
                            equipped,
                            action: widget.wallet,
                          ),
                        ),
                      ],
                      if (profile.email.isNotEmpty &&
                          ReadingScope.maybeOf(context)?.incognito != true &&
                          SecurityScope.maybeOf(context)?.sealed != true)
                        Semantics(
                          toggled: _showEmail,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(foregroundColor: ink),
                            icon: Icon(
                              _showEmail
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                            label: Text(
                              _showEmail ? profile.email : s.communityEmail,
                              textDirection: _showEmail
                                  ? TextDirection.ltr
                                  : null,
                            ),
                            onPressed: () =>
                                setState(() => _showEmail = !_showEmail),
                          ),
                        ),
                      if (profile.bio.isNotEmpty) ...[
                        const SizedBox(height: Space.sm),
                        Text(profile.bio),
                      ],
                      if (profile.bio.isEmpty)
                        TextButton(
                          onPressed: widget.edit,
                          style: TextButton.styleFrom(foregroundColor: ink),
                          child: Text(s.profileMediaAddBio),
                        ),
                      if (date != null)
                        Text(
                          s.communityJoined(
                            MaterialLocalizations.of(context)
                                .formatMonthYear(date.toLocal()),
                          ),
                        ),
                      const SizedBox(height: Space.md),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: Space.sm,
                        runSpacing: Space.sm,
                        children: [
                          pill(
                            Icons.diamond_outlined,
                            s.communityStones(profile.spiritStones),
                            action: widget.wallet,
                          ),
                          pill(
                            Icons.star_rounded,
                            rank == null
                                ? s.leaderboard
                                : s.communityRank(rank.rank),
                            action: () => showCommunityLeaderboardPage(
                              context,
                              repository: widget.repository,
                            ),
                          ),
                          pill(
                            Icons.local_fire_department,
                            s.communityStreak(profile.checkinStreak),
                          ),
                          if (_online case final count?)
                            pill(
                              Icons.people_rounded,
                              s.communityMembers(count),
                              action: () =>
                                  showProjectLink(context, ProjectLink.discord),
                            ),
                          if (profile.isSupporter)
                            pill(Icons.favorite, s.communitySupporter),
                          if (profile.isAdmin)
                            pill(Icons.verified_user, s.communityAdmin),
                        ],
                      ),
                      if (widget.social?.following != null ||
                          widget.social?.followers != null)
                        Padding(
                          padding: const EdgeInsets.only(top: Space.md),
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: Space.lg,
                            runSpacing: Space.sm,
                            children: [
                              if (widget.social?.following case final count?)
                                Text(s.profileFollowing(socialCount(count))),
                              if (widget.social?.followers case final count?)
                                Text(s.profileFollowers(socialCount(count))),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.repository case final DiscordSharing sharing
                    when !_private)
                  Wrap(
                    spacing: Space.sm,
                    children: [
                      if (level > 0)
                        TextButton.icon(
                          icon: const Icon(Icons.share_outlined),
                          label: Text(s.discordActivityLevel),
                          onPressed: () => shareDiscordActivity(
                            context,
                            sharing: sharing,
                            kind: 'level',
                            username: profile.username,
                            title: s.readerLevelTitle(level),
                            number: level,
                          ),
                        ),
                      if (local != null && local.streak > 0)
                        TextButton.icon(
                          icon: const Icon(
                            Icons.local_fire_department_outlined,
                          ),
                          label: Text(s.discordActivityStreak),
                          onPressed: () => shareDiscordActivity(
                            context,
                            sharing: sharing,
                            kind: 'streak',
                            username: profile.username,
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
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final cols =
                              constraints.maxWidth <
                                  MediaQuery.textScalerOf(context).scale(280)
                              ? 2
                              : 4;
                          return Wrap(
                            runSpacing: Space.md,
                            children: [
                              for (final (icon, value, label) in [
                                (
                                  Icons.schedule,
                                  s.insightHours(local.hours),
                                  s.time,
                                ),
                                (
                                  Icons.auto_stories_outlined,
                                  s.formatNumber(local.books),
                                  s.books,
                                ),
                                (
                                  Icons.local_fire_department,
                                  s.formatNumber(local.streak),
                                  s.dayStreak,
                                ),
                                (
                                  Icons.menu_book_rounded,
                                  s.formatNumber(local.chapters),
                                  s.chapters,
                                ),
                              ])
                                SizedBox(
                                  width: constraints.maxWidth / cols,
                                  child: Column(
                                    children: [
                                      Icon(
                                        icon,
                                        color: colors.primary,
                                        size: 20,
                                      ),
                                      Text(
                                        value,
                                        style: theme.textTheme.titleMedium,
                                      ),
                                      Text(
                                        label,
                                        style: theme.textTheme.labelMedium,
                                        textAlign: TextAlign.center,
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: Space.md),
                Card.filled(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(Space.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          children: [
                            Text(
                              s.communityLevelShort(s.formatNumber(level)),
                              style: theme.textTheme.titleMedium,
                            ),
                            if (rank != null)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.emoji_events_outlined,
                                    size: 18,
                                    color: colors.primary,
                                  ),
                                  const SizedBox(width: Space.xs),
                                  Flexible(
                                    child: Text(
                                      s.communityRank(rank.rank),
                                      style: TextStyle(color: colors.primary),
                                    ),
                                  ),
                                ],
                              ),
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
                            Text(
                              s.communityNextLevel(s.formatNumber(level + 1)),
                              style: theme.textTheme.labelMedium,
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                Card.filled(
                  margin: EdgeInsets.zero,
                  color: colors.tertiaryContainer,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact =
                          constraints.maxWidth <
                          MediaQuery.textScalerOf(context).scale(390);
                      final checkIn = FilledButton(
                        onPressed: widget.claim,
                        child: Text(
                          s.communityCheckIn,
                          textAlign: TextAlign.center,
                        ),
                      );
                      final streak = s.communityStreak(profile.checkinStreak);
                      final date = profile.lastCheckinDate;
                      final tile = ListTile(
                        leading: const Icon(Icons.local_fire_department),
                        title: Text(s.communityDailyReward),
                        subtitle: Text(
                          date.isEmpty
                              ? streak
                              : s.communityPair(
                                  streak,
                                  s.communityLastClaim(
                                    _calendarDate(context, date),
                                  ),
                                ),
                        ),
                        trailing: compact ? null : checkIn,
                      );
                      if (!compact) return tile;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          tile,
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                              Space.lg,
                              0,
                              Space.lg,
                              Space.md,
                            ),
                            child: checkIn,
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: Space.md),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _AchievementsStrip extends StatelessWidget {
  const _AchievementsStrip({
    required this.items,
    required this.username,
    required this.repository,
  });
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
          final detail = s.communityProgress(
            item.progress,
            item.threshold,
            item.tier,
            item.rewardXp,
          );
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
                      children: [
                        Text(item.description),
                        Text(detail),
                        Text(s.communityStones(item.rewardStones)),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: Text(s.close),
                      ),
                      if (item.isCompleted && repository is DiscordSharing)
                        TextButton.icon(
                          onPressed: () => Navigator.pop(dialog, true),
                          icon: const Icon(Icons.share_outlined),
                          label: Text(s.discordActivityAchievement),
                        ),
                    ],
                  ),
                );
                if (share == true &&
                    context.mounted &&
                    repository is DiscordSharing) {
                  await shareDiscordActivity(
                    context,
                    sharing: repository as DiscordSharing,
                    kind: 'achievement',
                    username: username,
                    title: item.name,
                    detail: item.tier,
                  );
                }
              },
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 28,
                    backgroundColor: item.isCompleted
                        ? colors.primaryContainer
                        : colors.surface,
                    child: item.icon.isEmpty
                        ? Icon(
                            item.isCompleted
                                ? Icons.verified_rounded
                                : Icons.emoji_events_outlined,
                          )
                        : Text(
                            item.icon,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                  const SizedBox(height: Space.sm),
                  Expanded(
                    child: Text(
                      item.name,
                      style: theme.textTheme.labelMedium,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  LinearProgressIndicator(
                    value: item.isCompleted
                        ? 1
                        : item.threshold > 0
                        ? (item.progress / item.threshold)
                              .clamp(0.0, 1.0)
                              .toDouble()
                        : 0,
                    semanticsLabel: detail,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
