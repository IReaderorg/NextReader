part of 'reading_hub.dart';

extension _ReadingLabels on AppStrings {
  String rankLabel(ReadingRank rank) => switch (rank) {
    ReadingRank.apprentice => insightApprentice,
    ReadingRank.pageSeeker => insightPageSeeker,
    ReadingRank.chapterScholar => insightChapterScholar,
    ReadingRank.libraryArchivist => insightLibraryArchivist,
    ReadingRank.grandChronicler => insightGrandChronicler,
  };

  String buddyLabel(ReadingInsights profile, ReadingStatistics value) =>
      switch (profile.buddy) {
        ReadingPrompt.start => insightBuddyStart,
        ReadingPrompt.continueStreak => insightBuddyKeep(value.currentStreak),
        ReadingPrompt.minutesLeft => insightBuddyLeft(
          profile.remainingMinutes,
          value.goals.dailyMinutes,
        ),
        ReadingPrompt.goalReached => insightBuddyReached,
        ReadingPrompt.goalStreak => insightBuddyStreak(value.currentStreak),
      };

  (String, String) badgeLabels(ReadingBadge item) => switch (item.id) {
    'first_chapter' => (insightFirstChapter, insightFirstChapterHint),
    'page_turner' => (insightPageTurner, insightPageTurnerHint(item.target)),
    'novel_devotee' => (
      insightNovelDevotee,
      insightPageTurnerHint(item.target),
    ),
    'streak_3' => (insightStreak3, insightStreak3Hint(item.target)),
    'streak_7' => (insightStreak7, insightStreak7Hint(item.target)),
    'hour_reader' => (insightHourReader, insightHourReaderHint(item.target)),
    'deep_diver' => (insightDeepDiver, insightDeepDiverHint),
    'audio_explorer' => (
      insightAudioExplorer,
      insightAudioExplorerHint(item.target),
    ),
    'wordsmith' => (insightWordsmith, insightWordsmithHint(item.target)),
    _ => (badge, ''),
  };

  String badgeAmount(ReadingBadge item) => switch (item.unit) {
    BadgeUnit.chapter => insightChaptersProgress(item.current, item.target),
    BadgeUnit.day => insightDaysProgress(item.current, item.target),
    BadgeUnit.minute => insightMinutesProgress(item.current, item.target),
    BadgeUnit.word => insightWordsProgress(item.current, item.target),
  };

  String shareText(ReadingInsights profile, ReadingStatistics value) =>
      insightShareSummary(
        level: profile.level,
        rank: rankLabel(profile.rank),
        xp: profile.xp,
        unlocked: profile.unlockedBadges,
        total: profile.badges.length,
        chapters: value.chapters,
        books: value.books,
        duration: insightDuration(value.totalSeconds, profile: true),
        streak: insightDays(value.currentStreak),
      );
}

class _ProgressStrip extends StatelessWidget {
  const _ProgressStrip({
    required this.current,
    required this.target,
    required this.color,
    required this.track,
    required this.height,
  });
  final int current, target;
  final Color color, track;
  final double height;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: Space.pill,
    child: SizedBox(
      height: height,
      child: ColoredBox(
        color: track,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: FractionallySizedBox(
            heightFactor: 1,
            widthFactor: target > 0
                ? (current / target).clamp(0, 1).toDouble()
                : 0,
            child: ColoredBox(color: color),
          ),
        ),
      ),
    ),
  );
}

class _BadgesSection extends StatelessWidget {
  const _BadgesSection({required this.profile});
  final ReadingInsights profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.l10n;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return _Section(
      title: strings.insightBadges,
      action: Text(
        strings.insightBadgeCount(
          profile.unlockedBadges,
          profile.badges.length,
        ),
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
      child: Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        children: [
          for (final item in profile.badges)
            SizedBox(width: 196 * scale, child: _BadgeCard(item)),
        ],
      ),
    );
  }
}

class _BadgeCard extends StatelessWidget {
  const _BadgeCard(this.badge);
  final ReadingBadge badge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    final (title, details) = strings.badgeLabels(badge);
    return MergeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: badge.unlocked
              ? colors.primaryContainer.withValues(alpha: .65)
              : colors.surfaceContainerHighest.withValues(alpha: .5),
          borderRadius: Space.control,
        ),
        child: Padding(
          padding: const EdgeInsets.all(Space.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    badge.unlocked
                        ? Icons.workspace_premium_rounded
                        : Icons.lock_outline_rounded,
                    semanticLabel: badge.unlocked
                        ? strings.insightUnlocked
                        : strings.insightLocked,
                    size: 18,
                    color: badge.unlocked
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(title, style: theme.textTheme.labelLarge),
                  ),
                ],
              ),
              if (details.isNotEmpty) ...[
                const SizedBox(height: Space.xs),
                Text(
                  details,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: Space.sm),
              _ProgressStrip(
                current: badge.current,
                target: badge.target,
                color: badge.unlocked ? colors.primary : colors.secondary,
                track: colors.outlineVariant.withValues(alpha: .45),
                height: 5,
              ),
              const SizedBox(height: Space.xs),
              Text(
                strings.badgeAmount(badge),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReadingBuddyCard extends StatelessWidget {
  const _ReadingBuddyCard({required this.value, required this.profile});
  final ReadingStatistics value;
  final ReadingInsights profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    return Material(
      color: colors.primaryContainer.withValues(alpha: .42),
      borderRadius: Space.card,
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  child: const Icon(Icons.auto_awesome_rounded, size: 24),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        strings.insightLevel(
                          profile.level,
                          strings.rankLabel(profile.rank),
                        ),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        strings.insightXp(
                          profile.xp,
                          profile.unlockedBadges,
                          profile.badges.length,
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: strings.insightShare,
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  onPressed: () => copyText(
                    context,
                    strings.shareText(profile, value),
                    success: strings.insightCopied,
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.md),
            _ProgressStrip(
              current: profile.levelCurrent,
              target: profile.levelTarget,
              color: colors.primary,
              track: colors.surface.withValues(alpha: .55),
              height: 7,
            ),
            const SizedBox(height: Space.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.pets_rounded, size: 16, color: colors.primary),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Text(
                    strings.buddyLabel(profile, value),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReadingMixCard extends StatelessWidget {
  const _ReadingMixCard({required this.profile});
  final ReadingInsights profile;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final strings = context.l10n;
    final visual = profile.visualPercent;
    final listening = profile.listeningPercent;
    return _Section(
      title: strings.insightMix,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ProgressStrip(
            current: visual,
            target: 100,
            color: colors.primary,
            track: colors.tertiary,
            height: Space.md,
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.lg,
            runSpacing: Space.sm,
            children: [
              for (final (icon, color, caption) in [
                (
                  Icons.menu_book_rounded,
                  colors.primary,
                  strings.insightReadingMix(
                    visual,
                    strings.insightDuration(profile.visualSeconds),
                  ),
                ),
                (
                  Icons.headphones_rounded,
                  colors.tertiary,
                  strings.insightListeningMix(
                    listening,
                    strings.insightDuration(profile.listeningSeconds),
                  ),
                ),
                (
                  Icons.speed_rounded,
                  colors.onSurfaceVariant,
                  strings.insightAverage(
                    strings.insightDuration(profile.averageDailySeconds),
                  ),
                ),
              ])
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: Space.sm),
                    Flexible(child: Text(caption)),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}
