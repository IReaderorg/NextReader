part of 'leaderboard_profile_page.dart';

String _hallTitle(AppStrings s, LeaderboardEntry entry) =>
    entry.levelTitle.trim().isEmpty
    ? s.readerLevelTitle(entry.level)
    : entry.levelTitle;

String? _hallTier(AppStrings s, String tier) => switch (tier) {
  'legend' => s.hallLegend,
  'diamond' => s.hallDiamond,
  'platinum' => s.hallPlatinum,
  'gold' => s.hallGold,
  'silver' => s.hallSilver,
  'bronze' => s.hallBronze,
  _ => null,
};

/// Navigation uses the actual row, including its identity flag. No username
/// lookup, account request, avatar download or new refresh timer.
class _HallTarget extends StatelessWidget {
  const _HallTarget({
    required this.entry,
    required this.placement,
    required this.child,
  });
  final LeaderboardEntry entry;
  final String placement;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      key: ValueKey(('hall', placement, entry.userId)),
      borderRadius: Space.card,
      onTap: () {
        if (!context.mounted ||
            ModalRoute.of(context)?.isCurrent != true ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        final owner = SecurityScope.maybeOf(context);
        if (owner?.sealed == true) return;
        final session = owner?.coverSession;
        final incognito = ReadingScope.maybeOf(context)?.incognito == true;
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (detail) {
              final security = SecurityScope.maybeOf(detail);
              final hidden = ReadingScope.maybeOf(detail)?.incognito == true;
              if (!identical(owner, security) ||
                  security?.sealed == true ||
                  security?.coverSession != session ||
                  hidden != incognito) {
                return Scaffold(
                  appBar: AppBar(),
                  body: Center(
                    child: TextButton(
                      onPressed: () => Navigator.maybePop(detail),
                      child: Text(detail.l10n.back),
                    ),
                  ),
                );
              }
              return _HallReaderDetail(entry, incognito: incognito);
            },
          ),
        );
      },
      child: child,
    ),
  );
}

class _HallReaderDetail extends StatelessWidget {
  const _HallReaderDetail(this.entry, {required this.incognito});
  final LeaderboardEntry entry;
  final bool incognito;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    final name = _rankName(
      s,
      entry.username,
      entry.isCurrentUser && !incognito,
    );
    final level = s.communityLevelShort(s.formatNumber(entry.level));
    final medal = _medal(colors, entry.rank);
    final minutes = entry.totalReadingTimeMinutes;
    final stats = [
      (Icons.emoji_events, s.communityRank(entry.rank), s.hallRank, medal),
      (Icons.star_rounded, s.hallDuration(minutes), s.hallTime, colors.primary),
      (
        Icons.menu_book_rounded,
        s.formatNumber(entry.totalChaptersRead),
        s.chapters,
        colors.tertiary,
      ),
      (
        Icons.local_fire_department,
        s.formatNumber(entry.readingStreak),
        s.dayStreak,
        colors.error,
      ),
      (
        Icons.speed,
        s.formatNumber(entry.booksCompleted),
        s.hallFinished,
        colors.secondary,
      ),
      (
        Icons.star_rounded,
        s.formatNumber(minutes),
        s.hallMinutes,
        colors.primary,
      ),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 32),
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: Space.card,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: MediaQuery.highContrastOf(context)
                          ? [colors.primary, colors.primary]
                          : const [Color(0xff7b2ff7), Color(0xff4a1fb0)],
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                    child: DefaultTextStyle(
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium!.copyWith(
                        color: MediaQuery.highContrastOf(context)
                            ? colors.onPrimary
                            : Colors.white,
                      ),
                      child: Column(
                        children: [
                          Stack(
                            alignment: Alignment.bottomCenter,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(
                                  bottom: Space.sm,
                                ),
                                child: _RankAvatar(
                                  entry.username,
                                  entry.rank,
                                  size: 100,
                                ),
                              ),
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: medal,
                                  borderRadius: Space.control,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 3,
                                  ),
                                  child: Text(
                                    level,
                                    style: TextStyle(
                                      color: entry.rank <= 3
                                          ? Colors.black87
                                          : colors.onSurface,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: Space.sm),
                          Text(
                            name,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 24,
                            ),
                          ),
                          Text(_hallTitle(s, entry)),
                          if (_hallTier(s, entry.tier) case final tier?) ...[
                            const SizedBox(height: Space.sm),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: Colors.white54),
                                color: Colors.black12,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 6,
                                ),
                                child: Text(
                                  tier,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                SectionHeader(s.readingStatistics),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final narrow =
                        constraints.maxWidth <
                        MediaQuery.textScalerOf(context).scale(240);
                    return Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final (icon, value, label, accent) in stats)
                          SizedBox(
                            width: narrow
                                ? constraints.maxWidth
                                : (constraints.maxWidth - 10) / 2,
                            child: Card.filled(
                              margin: EdgeInsets.zero,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 14,
                                ),
                                child: Column(
                                  children: [
                                    Icon(icon, size: 22, color: accent),
                                    const SizedBox(height: 6),
                                    Text(
                                      value,
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                    Text(
                                      label,
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.labelMedium,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
                if (entry.xpToNextLevel > 0) ...[
                  const SizedBox(height: 10),
                  Card.filled(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            spacing: Space.sm,
                            children: [
                              Text(level, style: theme.textTheme.titleSmall),
                              Text(s.hallXp(entry.xp, entry.xpToNextLevel)),
                            ],
                          ),
                          const SizedBox(height: Space.sm),
                          LinearProgressIndicator(
                            minHeight: 8,
                            borderRadius: Space.control,
                            value: (entry.xp / entry.xpToNextLevel)
                                .clamp(0.0, 1.0)
                                .toDouble(),
                            semanticsLabel: s.hallXp(
                              entry.xp,
                              entry.xpToNextLevel,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else if (entry.xp > 0)
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: Space.sm,
                    children: [Text(level), Text(s.communityXp(entry.xp))],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
