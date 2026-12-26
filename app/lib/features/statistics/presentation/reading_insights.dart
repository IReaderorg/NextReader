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
    'first_book' => (statsFirstBook, statsFirstBookHint),
    'streak_30' => (statsMonthly, insightStreak3Hint(item.target)),
    'books_5' => (statsAvid, statsFinishBooks(item.target)),
    'books_10' => (statsLover, statsFinishBooks(item.target)),
    'books_25' => (statsRegular, statsFinishBooks(item.target)),
    'books_50' => (statsBibliophile, statsFinishBooks(item.target)),
    'night_owl' => (statsNight, statsNightHint),
    'early_bird' => (statsEarly, statsEarlyHint),
    'marathon' => (statsMarathon, statsMarathonHint),
    'quote_collector' => (statsCollector, statsCollectorHint),
    _ => (badge, ''),
  };

  String badgeAmount(ReadingBadge item) => switch (item.unit) {
    BadgeUnit.chapter => insightChaptersProgress(item.current, item.target),
    BadgeUnit.day => insightDaysProgress(item.current, item.target),
    BadgeUnit.minute => insightMinutesProgress(item.current, item.target),
    BadgeUnit.word => insightWordsProgress(item.current, item.target),
    BadgeUnit.book ||
    BadgeUnit.quote ||
    BadgeUnit.session => statsProgress(item.current, item.target),
  };

  String levelName(ReadingInsights profile) => switch (profile.readingLevel) {
    final level? => insightLevel(level.level, readerLevelTitle(level.level)),
    null => insightLevel(profile.level, rankLabel(profile.rank)),
  };

  String shareText(ReadingInsights profile, ReadingStatistics value) =>
      insightShareSummary(
        level: profile.readingLevel?.level ?? profile.level,
        rank: switch (profile.readingLevel) {
          final level? => readerLevelTitle(level.level),
          null => rankLabel(profile.rank),
        },
        xp: profile.readingLevel?.experience ?? profile.xp,
        unlocked: profile.unlockedBadges,
        total: profile.badges.length,
        chapters: value.chapters,
        books: value.books,
        duration: insightDuration(value.totalSeconds),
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
    child: LinearProgressIndicator(
      value: target > 0 ? (current / target).clamp(0, 1).toDouble() : 0,
      color: color,
      backgroundColor: track,
      minHeight: height,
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
    const extras = {
      'page_turner',
      'hour_reader',
      'deep_diver',
      'audio_explorer',
      'wordsmith',
    };
    final main = profile.badges.where((b) => !extras.contains(b.id)).toList();
    final bonus = profile.badges.where((b) => extras.contains(b.id)).toList();
    final earned = main.where((b) => b.unlocked).toList();
    final pending = main.where((b) => !b.unlocked).toList();
    Widget cards(Iterable<ReadingBadge> badges) => Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      children: [
        for (final item in badges)
          SizedBox(width: 196 * scale, child: _BadgeCard(item)),
      ],
    );
    return _Section(
      title: strings.insightBadges,
      action: Text(
        strings.insightBadgeCount(earned.length, main.length),
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (earned.isNotEmpty) ...[
            _BadgeStrip(earned.take(6).toList(growable: false)),
            const SizedBox(height: Space.md),
          ],
          if (pending.isNotEmpty) ...[
            Text(strings.statsNext, style: theme.textTheme.titleSmall),
            const SizedBox(height: Space.sm),
            _BadgeStrip(pending.take(3).toList(growable: false)),
            const SizedBox(height: Space.md),
          ],
          if (earned.length > 6)
            ExpansionTile(
              key: const PageStorageKey('reading-more-earned-badges'),
              tilePadding: EdgeInsets.zero,
              title: Text(strings.insightMoreUnlocked),
              children: [cards(earned.skip(6))],
            ),
          if (pending.length > 3)
            ExpansionTile(
              key: const PageStorageKey('reading-locked-badges'),
              tilePadding: EdgeInsets.zero,
              title: Text(strings.insightLocked),
              children: [cards(pending.skip(3))],
            ),
          if (bonus.isNotEmpty)
            ExpansionTile(
              key: const PageStorageKey('reading-extra-badges'),
              tilePadding: EdgeInsets.zero,
              title: Text(strings.statsExtra),
              subtitle: Text(
                strings.insightBadgeCount(
                  bonus.where((b) => b.unlocked).length,
                  bonus.length,
                ),
              ),
              children: [cards(bonus)],
            ),
        ],
      ),
    );
  }
}

class _BadgeStrip extends StatelessWidget {
  const _BadgeStrip(this.badges);
  final List<ReadingBadge> badges;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    final earned = badges.first.unlocked;
    final compact = earned && badges.every((badge) => badge.xpReward == null);
    return SizedBox(
      height: 66 + scale * (compact ? 42 : 62),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = ((constraints.maxWidth - 2 * Space.sm) / 3)
              .clamp(88 * scale, 112 * scale)
              .toDouble();
          return ListView.separated(
            key: PageStorageKey(earned ? 'reading-earned' : 'reading-next'),
            scrollDirection: Axis.horizontal,
            itemCount: badges.length,
            separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
            itemBuilder: (context, index) {
              final badge = badges[index];
              final reward = badge.unlocked ? badge.xpReward : null;
              final (title, _) = strings.badgeLabels(badge);
              final foreground = earned
                  ? colors.onSecondaryContainer
                  : colors.onSurfaceVariant;
              return SizedBox(
                width: width,
                child: Material(
                  color: earned
                      ? colors.secondaryContainer
                      : colors.surfaceContainerHighest,
                  borderRadius: Space.control,
                  child: InkWell(
                    borderRadius: Space.control,
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        scrollable: true,
                        content: _BadgeCard(badge),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: Text(
                              MaterialLocalizations.of(context)
                                  .closeButtonLabel,
                            ),
                          ),
                        ],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            switch (badge.id) {
                              'night_owl' => Icons.nights_stay_rounded,
                              'early_bird' => Icons.wb_sunny_rounded,
                              _ => switch (badge.unit) {
                                BadgeUnit.day =>
                                  Icons.local_fire_department_rounded,
                                BadgeUnit.chapter ||
                                BadgeUnit.book => Icons.menu_book_rounded,
                                BadgeUnit.quote => Icons.format_quote_rounded,
                                BadgeUnit.minute => Icons.timer_rounded,
                                _ => Icons.workspace_premium_rounded,
                              },
                            },
                            size: 36,
                            color: foreground,
                            semanticLabel: earned
                                ? strings.insightUnlocked
                                : strings.insightLocked,
                          ),
                          const SizedBox(height: Space.xs),
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: foreground,
                            ),
                          ),
                          if (!earned || reward != null) ...[
                            const SizedBox(height: Space.xs),
                            Text(
                              reward == null
                                  ? strings.statsProgress(
                                      badge.current,
                                      badge.target,
                                    )
                                  : strings.insightBadgeReward(reward),
                              semanticsLabel: reward == null
                                  ? strings.badgeAmount(badge)
                                  : strings.insightBadgeRewardLabel(reward),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: foreground,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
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
              if (badge.xpReward case final reward? when badge.unlocked) ...[
                const SizedBox(height: Space.xs),
                Text(
                  strings.insightBadgeReward(reward),
                  semanticsLabel: strings.insightBadgeRewardLabel(reward),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.primary,
                  ),
                ),
              ],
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

Future<void> _showReadingLevel(
  BuildContext context,
  ReadingInsights profile,
) => showDialog<void>(
  context: context,
  builder: (context) {
    final strings = context.l10n;
    final level = profile.readingLevel!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget progress(String title, String detail, int current, int target) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            Text(detail, style: theme.textTheme.bodyMedium),
            const SizedBox(height: Space.sm),
            _ProgressStrip(
              current: current,
              target: target,
              color: colors.primary,
              track: colors.surfaceContainerHighest,
              height: 6,
            ),
          ],
        );
    return AlertDialog(
      scrollable: true,
      title: Text(strings.readingLevelDetails),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          progress(
            strings.levelName(profile),
            strings.readingLevelHours(level.hours, level.targetHours),
            level.hours,
            level.targetHours,
          ),
          const SizedBox(height: Space.lg),
          progress(
            strings.readingBuddyLevel(level.buddyLevel),
            strings.readingLocalExperience(level.experience, level.targetXp),
            level.experience,
            level.targetXp,
          ),
          const SizedBox(height: Space.sm),
          Text(strings.readingLocalExperienceHint),
          const Divider(height: Space.xl),
          Text(strings.readingClassicRank, style: theme.textTheme.labelLarge),
          progress(
            strings.insightLevel(
              profile.level,
              strings.rankLabel(profile.rank),
            ),
            strings.insightXp(
              profile.xp,
              profile.unlockedBadges,
              profile.badges.length,
            ),
            profile.levelCurrent,
            profile.levelTarget,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  },
);

class _ReadingBuddyCard extends StatelessWidget {
  const _ReadingBuddyCard({required this.value, required this.profile});
  final ReadingStatistics value;
  final ReadingInsights profile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = context.l10n;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: Space.card,
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [colors.primaryContainer, colors.tertiaryContainer],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          children: [
            Row(
              children: [
                Flexible(
                  child: profile.readingLevel == null
                      ? Chip(
                          avatar: const Icon(Icons.star_rounded),
                          label: Text(strings.levelName(profile)),
                        )
                      : ActionChip(
                          avatar: const Icon(Icons.star_rounded),
                          tooltip: strings.readingLevelDetails,
                          label: Text(strings.levelName(profile)),
                          onPressed: () => _showReadingLevel(context, profile),
                        ),
                ),
                const SizedBox(width: Space.sm),
                IconButton.filledTonal(
                  tooltip: strings.libraryCareCopyProfile,
                  icon: const Icon(Icons.copy_rounded),
                  onPressed: () => copyText(
                    context,
                    strings.shareText(profile, value),
                    success: strings.insightCopied,
                  ),
                ),
              ],
            ),
            ExcludeSemantics(
              child: Text(
                switch (profile.buddy) {
                  ReadingPrompt.goalReached ||
                  ReadingPrompt.goalStreak => '\u{1F929}',
                  ReadingPrompt.start => '\u{1F430}',
                  _ => '\u{1F4D6}',
                },
                textScaler: TextScaler.noScaling,
                style: const TextStyle(fontSize: 64),
              ),
            ),
            const SizedBox(height: Space.md),
            Material(
              borderRadius: Space.control,
              color: colors.surface,
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Column(
                  children: [
                    Text(
                      strings.buddyLabel(profile, value),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: Space.xs),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: Space.sm,
                      children: [
                        Text(strings.today),
                        Text(
                          value.sessions == 0
                              ? strings.insightNoSessions
                              : strings.insightDuration(value.todaySeconds),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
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
            track: visual == 0 && listening == 0
                ? colors.outlineVariant
                : colors.tertiary,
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
