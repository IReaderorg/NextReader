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
    final pending = main.where((b) => !b.unlocked).toList()
      ..sort((a, b) {
        final progress = (b.current * a.target).compareTo(a.current * b.target);
        return progress != 0 ? progress : a.id.compareTo(b.id);
      });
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
        strings.insightBadgeCount(main.length - pending.length, main.length),
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (earned.isNotEmpty) ...[
            SizedBox(
              height: 66 + scale * 42,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: earned.length,
                separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
                itemBuilder: (context, index) {
                  final badge = earned[index];
                  final (title, _) = strings.badgeLabels(badge);
                  return SizedBox(
                    width: 106 * scale,
                    child: Material(
                      color: theme.colorScheme.secondaryContainer,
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
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              switch (badge.id) {
                                'night_owl' => Icons.nights_stay_rounded,
                                'early_bird' => Icons.wb_sunny_rounded,
                                'streak_3' || 'streak_7' || 'streak_30' =>
                                  Icons.local_fire_department_rounded,
                                'first_chapter' ||
                                'first_book' => Icons.menu_book_rounded,
                                _ => Icons.workspace_premium_rounded,
                              },
                              size: 36,
                              color: theme.colorScheme.onSecondaryContainer,
                              semanticLabel: strings.insightUnlocked,
                            ),
                            const SizedBox(height: Space.xs),
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelMedium,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: Space.md),
          ],
          if (pending.isNotEmpty) ...[
            Text(strings.statsNext, style: theme.textTheme.titleSmall),
            const SizedBox(height: Space.sm),
            for (final badge in pending.take(3))
              Padding(
                padding: const EdgeInsets.only(bottom: Space.xs),
                child: _BadgeCard(badge),
              ),
            const SizedBox(height: Space.md),
          ],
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
                  child: Chip(
                    avatar: const Icon(Icons.star_rounded),
                    label: Text(
                      strings.insightLevel(
                        profile.level,
                        strings.rankLabel(profile.rank),
                      ),
                      softWrap: true,
                    ),
                  ),
                ),
                const SizedBox(width: Space.sm),
                IconButton.filledTonal(
                  tooltip: strings.insightShare,
                  icon: const Icon(Icons.ios_share_rounded),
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
