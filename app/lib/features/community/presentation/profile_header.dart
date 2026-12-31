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
    _summary = _loadSummary();
  }

  @override
  void didUpdateWidget(_ProfileHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.id != widget.profile.id ||
        oldWidget.profile.level != widget.profile.level ||
        oldWidget.profile.xp != widget.profile.xp ||
        !identical(oldWidget.repository, widget.repository)) {
      _summary = _loadSummary();
      if (oldWidget.profile.id != widget.profile.id ||
          !identical(oldWidget.repository, widget.repository)) {
        _requested = false;
        _rank = null;
        _requestStanding();
      }
    }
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
          if (active()) {
            setState(() {
              _rank = rank;
              // Re-read local summary after ownRank persisted remote high-water marks.
              _summary = _loadSummary();
            });
          }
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

  Future<ProfileSummary>? _summary;

  Future<ProfileSummary>? _loadSummary() => switch (widget.repository) {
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
      final rawLocal = _private ? null : snapshot.data;
      final profile = widget.profile;
      final s = context.l10n;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final rank = _rank;
      int higher(int a, int b) => a >= b ? a : b;
      final ProfileSummary? local = rawLocal == null
          ? null
          : rank == null
          ? rawLocal
          : (
              hours: higher(rawLocal.hours, rank.totalReadingTimeMinutes ~/ 60),
              books: higher(rawLocal.books, rank.booksCompleted),
              chapters: higher(rawLocal.chapters, rank.totalChaptersRead),
              streak: higher(rawLocal.streak, rank.readingStreak),
              level: higher(rawLocal.level, higher(profile.level, rank.level)),
              xp: rank.level > rawLocal.level
                  ? rank.xp
                  : higher(rawLocal.xp, rank.xp),
              progress: rank.level > rawLocal.level && rank.xpToNextLevel > 0
                  ? (rank.xp / rank.xpToNextLevel).clamp(0.0, 1.0)
                  : rawLocal.progress,
            );
      final level = higher(
        local?.level ?? profile.level,
        rank?.level ?? profile.level,
      );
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
      final dark = theme.brightness == Brightness.dark;
      final highContrast = MediaQuery.highContrastOf(context);
      final ink = colors.onSurface;
      String socialCount(int value) => value >= 1000
          ? s.profileCountLimit(s.formatNumber(value))
          : s.formatNumber(value);
      Widget pill(IconData icon, String label, {VoidCallback? action}) =>
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: Space.pill,
              color: colors.surfaceContainerHigh,
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: .42),
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: Space.pill,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: action,
                borderRadius: Space.pill,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.md,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 16, color: colors.primary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.md, 0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: Space.card,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: highContrast
                      ? [
                          colors.surfaceContainerHigh,
                          colors.surfaceContainerLow,
                        ]
                      : [
                          Color.alphaBlend(
                            colors.primaryContainer.withValues(
                              alpha: dark ? .28 : .45,
                            ),
                            colors.surfaceContainerLow,
                          ),
                          colors.surfaceContainerLow,
                        ],
                ),
                border: Border.all(
                  color: colors.outlineVariant.withValues(alpha: .38),
                ),
              ),
              child: ClipRRect(
                borderRadius: Space.card,
                child: _ProfileImage(
                  profile: profile,
                  repository: widget.repository,
                  verify: widget.verify,
                  foreground: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: Space.xl,
                      horizontal: Space.lg,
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
                          const SizedBox(height: Space.sm),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: colors.secondaryContainer.withValues(
                                alpha: dark ? .65 : .85,
                              ),
                              borderRadius: Space.pill,
                            ),
                            child: Text(
                              s.communityLevelShort(s.formatNumber(level)),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.onSecondaryContainer,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: Space.sm),
                          Text(
                            name,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              color: ink,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            local == null
                                ? s.accountLevel(profile)
                                : s.readerLevelTitle(level),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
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
                              ReadingScope.maybeOf(context)?.incognito !=
                                  true &&
                              SecurityScope.maybeOf(context)?.sealed != true)
                            Semantics(
                              toggled: _showEmail,
                              child: TextButton.icon(
                                icon: Icon(
                                  _showEmail
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                  size: 18,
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
                            const SizedBox(height: Space.xs),
                            Text(
                              profile.bio,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (profile.bio.isEmpty)
                            TextButton(
                              onPressed: widget.edit,
                              child: Text(s.profileMediaAddBio),
                            ),
                          if (date != null)
                            Text(
                              s.communityJoined(
                                MaterialLocalizations.of(context)
                                    .formatMonthYear(date.toLocal()),
                              ),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.onSurfaceVariant,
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
                                Icons.local_fire_department_rounded,
                                s.communityStreak(profile.checkinStreak),
                              ),
                              if (_online case final count?)
                                pill(
                                  Icons.people_rounded,
                                  s.communityMembers(count),
                                  action: () => showProjectLink(
                                    context,
                                    ProjectLink.discord,
                                  ),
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
                                  if (widget.social?.following
                                      case final count?)
                                    Text(
                                      s.profileFollowing(socialCount(count)),
                                      style: theme.textTheme.labelLarge,
                                    ),
                                  if (widget.social?.followers
                                      case final count?)
                                    Text(
                                      s.profileFollowers(socialCount(count)),
                                      style: theme.textTheme.labelLarge,
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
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
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: colors.outlineVariant.withValues(alpha: .35),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: Space.sm,
                          runSpacing: Space.xs,
                          children: [
                            Text(
                              s.communityLevelShort(s.formatNumber(level)),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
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
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                            color: colors.primary,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            Text(
                              s.communityXp(local?.xp ?? profile.xp),
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: colors.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (local != null) ...[
                          const SizedBox(height: Space.sm + 2),
                          LinearProgressIndicator(
                            value: local.progress,
                            minHeight: 8,
                            borderRadius: Space.pill,
                          ),
                          if (level < 20) ...[
                            const SizedBox(height: Space.sm),
                            Text(
                              s.communityNextLevel(s.formatNumber(level + 1)),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                Builder(
                  builder: (context) {
                    final checkedIn = profile.checkedInToday();
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        color: checkedIn ? colors.surfaceContainerLow : null,
                        gradient: checkedIn
                            ? null
                            : LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  Color.alphaBlend(
                                    colors.primaryContainer.withValues(
                                      alpha: dark ? .22 : .35,
                                    ),
                                    colors.surfaceContainerLow,
                                  ),
                                  colors.surfaceContainerLow,
                                ],
                              ),
                        border: Border.all(
                          color: checkedIn
                              ? colors.outlineVariant.withValues(alpha: .45)
                              : colors.primary.withValues(alpha: .35),
                        ),
                      ),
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
                          final streak = s.communityStreak(
                            profile.checkinStreak,
                          );
                          final date = profile.lastCheckinDate;
                          final iconBadge = Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: colors.primaryContainer.withValues(
                                alpha: checkedIn
                                    ? (dark ? .35 : .6)
                                    : (dark ? .55 : .85),
                              ),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              checkedIn
                                  ? Icons.check_circle_rounded
                                  : Icons.local_fire_department_rounded,
                              color: checkedIn
                                  ? colors.primary
                                  : colors.onPrimaryContainer,
                            ),
                          );
                          final tile = ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: Space.md,
                              vertical: Space.xs,
                            ),
                            leading: iconBadge,
                            title: Text(
                              checkedIn ? streak : s.communityDailyReward,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Text(
                              checkedIn
                                  ? (date.isEmpty
                                        ? s.communityCheckedIn(
                                            profile.checkinStreak,
                                          )
                                        : s.communityLastClaim(
                                            _calendarDate(context, date),
                                          ))
                                  : (date.isEmpty
                                        ? streak
                                        : s.communityPair(
                                            streak,
                                            s.communityLastClaim(
                                              _calendarDate(context, date),
                                            ),
                                          )),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            trailing: compact
                                ? null
                                : (checkedIn
                                      ? const CheckedInBadge()
                                      : checkIn),
                          );
                          if (!compact || checkedIn) return tile;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              tile,
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  Space.md,
                                  0,
                                  Space.md,
                                  Space.md,
                                ),
                                child: checkIn,
                              ),
                            ],
                          );
                        },
                      ),
                    );
                  },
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
    final dark = theme.brightness == Brightness.dark;
    final s = context.l10n;
    return SizedBox(
      height: 128 + MediaQuery.textScalerOf(context).scale(34),
      child: ListView.separated(
        padding: const EdgeInsets.all(Space.md),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: Space.sm + 2),
        itemBuilder: (_, index) {
          final item = items[index];
          final detail = s.communityProgress(
            item.progress,
            item.threshold,
            item.tier,
            item.rewardXp,
          );
          final ratio = item.isCompleted
              ? 1.0
              : item.threshold > 0
              ? (item.progress / item.threshold).clamp(0.0, 1.0).toDouble()
              : 0.0;
          return SizedBox(
            width: 108,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: item.isCompleted
                    ? Color.alphaBlend(
                        colors.primaryContainer.withValues(
                          alpha: dark ? .24 : .35,
                        ),
                        colors.surfaceContainerHigh,
                      )
                    : colors.surfaceContainerHigh.withValues(alpha: .72),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: item.isCompleted
                      ? colors.primary.withValues(alpha: .5)
                      : colors.outlineVariant.withValues(alpha: .32),
                ),
              ),
              child: Material(
                type: MaterialType.transparency,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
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
                            const SizedBox(height: Space.xs),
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
                  child: Padding(
                    padding: const EdgeInsets.all(Space.sm + 2),
                    child: Column(
                      children: [
                        Container(
                          width: 46,
                          height: 46,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: item.isCompleted
                                ? colors.primaryContainer
                                : colors.surfaceContainerHighest,
                          ),
                          child: item.icon.isEmpty
                              ? Icon(
                                  item.isCompleted
                                      ? Icons.verified_rounded
                                      : Icons.emoji_events_outlined,
                                  size: 22,
                                  color: item.isCompleted
                                      ? colors.onPrimaryContainer
                                      : colors.onSurfaceVariant,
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
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(height: Space.xs),
                        LinearProgressIndicator(
                          value: ratio,
                          minHeight: 5,
                          borderRadius: Space.pill,
                          semanticsLabel: detail,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
