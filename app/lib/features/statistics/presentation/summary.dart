part of 'reading_hub.dart';

typedef _Metric = ({String label, String value, IconData icon});

class _Summary extends StatelessWidget {
  const _Summary({required this.value});
  final ReadingStatistics value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (value.insights == null) ...[
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: Space.card,
              gradient: LinearGradient(
                begin: AlignmentDirectional.topStart,
                end: AlignmentDirectional.bottomEnd,
                colors: [
                  colors.primaryContainer,
                  colors.secondaryContainer,
                  colors.tertiaryContainer,
                ],
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Column(
                children: [
                  const SizedBox(
                    height: 116,
                    child: FittedBox(child: OpenBookIllustration()),
                  ),
                  const SizedBox(height: Space.md),
                  Material(
                    color: colors.surface,
                    borderRadius: Space.control,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: Space.xl,
                        vertical: Space.md,
                      ),
                      child: Column(
                        children: [
                          Text(
                            context.l10n.today,
                            style: theme.textTheme.titleMedium,
                          ),
                          Text(
                            value.sessions == 0
                                ? context.l10n.insightNoSessions
                                : context.l10n.insightDuration(
                                    value.todaySeconds,
                                  ),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: Space.lg),
        ],
        _Metrics(
          items: [
            (
              label: context.l10n.chapters,
              value: context.l10n.formatNumber(value.chapters),
              icon: Icons.menu_book_rounded,
            ),
            (
              label: context.l10n.books,
              value: context.l10n.formatNumber(value.books),
              icon: Icons.check_circle_outline_rounded,
            ),
            (
              label: context.l10n.time,
              value: context.l10n.insightDuration(value.totalSeconds),
              icon: Icons.schedule_rounded,
            ),
          ],
          columns: 3,
        ),
        const SizedBox(height: Space.lg),
        if (value.insights case final profile?)
          _ProgressPair(value: value, profile: profile)
        else
          _Metrics(
            items: [
              (
                label: context.l10n.dayStreak,
                value: context.l10n.formatNumber(value.currentStreak),
                icon: Icons.local_fire_department_rounded,
              ),
              (
                label: context.l10n.insightActiveDays,
                value: context.l10n.formatNumber(value.activeDays),
                icon: Icons.calendar_today_rounded,
              ),
            ],
            columns: 2,
          ),
      ],
    );
  }
}

class _ProgressPair extends StatelessWidget {
  const _ProgressPair({required this.value, required this.profile});
  final ReadingStatistics value;
  final ReadingInsights profile;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget card(
      IconData icon,
      String title,
      String subtitle,
      Widget progress,
    ) => Material(
      color: colors.surfaceContainerLow,
      borderRadius: Space.card,
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: MergeSemantics(
          child: Column(
            children: [
              Icon(icon, size: 32, color: colors.primary),
              Text(
                title,
                style: theme.textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              Text(
                subtitle,
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: Space.sm),
              progress,
            ],
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, size) {
        final paired =
            size.maxWidth >= MediaQuery.textScalerOf(context).scale(240);
        final width = paired ? (size.maxWidth - Space.md) / 2 : size.maxWidth;
        return Wrap(
          spacing: Space.md,
          runSpacing: Space.md,
          children: [
            SizedBox(
              width: width,
              child: card(
                Icons.local_fire_department_rounded,
                strings.dayStreak,
                strings.insightDays(value.currentStreak),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: Space.xs,
                  children: [
                    Text(
                      strings.longestStreak,
                      style: theme.textTheme.labelSmall,
                    ),
                    Text(
                      strings.formatNumber(value.longestStreak),
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              width: width,
              child: card(
                Icons.star_rounded,
                strings.levelName(profile),
                switch (profile.readingLevel) {
                  final level? => strings.readingLocalExperience(
                    level.experience,
                    level.targetXp,
                  ),
                  null => strings.insightXp(
                    profile.xp,
                    profile.unlockedBadges,
                    profile.badges.length,
                  ),
                },
                Column(
                  children: [
                    _ProgressStrip(
                      current:
                          profile.readingLevel?.hours ?? profile.levelCurrent,
                      target:
                          profile.readingLevel?.targetHours ??
                          profile.levelTarget,
                      color: colors.primary,
                      track: colors.outlineVariant,
                      height: 7,
                    ),
                    if (profile.readingLevel case final level?) ...[
                      const SizedBox(height: Space.xs),
                      Text(
                        strings.readingLevelHours(
                          level.hours,
                          level.targetHours,
                        ),
                        style: theme.textTheme.labelSmall,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Metrics extends StatelessWidget {
  const _Metrics({required this.items, required this.columns});
  final List<_Metric> items;
  final int columns;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tones = [
      (colors.primaryContainer, colors.onPrimaryContainer),
      (colors.secondaryContainer, colors.onSecondaryContainer),
      (colors.tertiaryContainer, colors.onTertiaryContainer),
    ];
    return LayoutBuilder(
      builder: (context, size) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final count = ((size.maxWidth + Space.md) / (82 * scale + Space.md))
            .floor()
            .clamp(1, columns);
        final width = (size.maxWidth - Space.md * (count - 1)) / count;
        return Wrap(
          spacing: Space.md,
          runSpacing: Space.md,
          children: [
            for (final (i, item) in items.indexed)
              SizedBox(
                width: width,
                child: Material(
                  color: tones[i].$1,
                  borderRadius: Space.card,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.sm,
                      vertical: Space.lg,
                    ),
                    child: MergeSemantics(
                      child: Column(
                        children: [
                          Icon(item.icon, color: tones[i].$2),
                          const SizedBox(height: Space.sm),
                          Text(
                            item.value,
                            style: theme.textTheme.titleLarge?.copyWith(
                              color: tones[i].$2,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          Text(
                            item.label,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: tones[i].$2,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({required this.value});
  final ReadingStatistics value;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final material = MaterialLocalizations.of(context);
    final strings = context.l10n;
    final rows = [
      (strings.statsTotalTime, strings.insightDuration(value.totalSeconds)),
      if (value.insights?.currentlyReading case final count?)
        (strings.statsCurrentlyReading, material.formatDecimal(count)),
      if (value.insights case final profile?)
        (strings.reading, strings.insightDuration(profile.visualSeconds)),
      (
        strings.insightListening,
        strings.insightDuration(
          value.insights?.listeningSeconds ?? value.listeningSeconds,
        ),
      ),
      (strings.insightActiveDays, material.formatDecimal(value.activeDays)),
      (strings.insightSessions, material.formatDecimal(value.sessions)),
      (strings.words, material.formatDecimal(value.words)),
      (strings.readingSpeed, strings.readingRate(value.wordsPerMinute)),
      if (ReadingScope.maybeOf(context) case final prefs?)
        (
          strings.insightPreferredSpeed,
          strings.optionsWpmValue(prefs.readerOptions.readingSpeedWpm),
        ),
      if (value.insights case final profile?) ...[
        (
          strings.insightPerSession,
          strings.insightDuration(profile.averageSessionSeconds),
        ),
        (
          strings.insightPerDay,
          strings.insightDuration(profile.averageDailySeconds),
        ),
      ] else
        (
          strings.insightPerDay,
          strings.insightDuration(
            value.activeDays > 0
                ? (value.totalSeconds / value.activeDays).round()
                : 0,
          ),
        ),
      (strings.longestStreak, strings.insightDays(value.longestStreak)),
      (
        strings.lastRead,
        value.lastDay == null
            ? strings.insightNoDate
            : value.lastDay == value.today
            ? strings.today
            : _date(context, value.lastDay!),
      ),
    ];
    return _Section(
      title: context.l10n.statistics,
      child: LayoutBuilder(
        builder: (context, size) {
          final paired =
              size.maxWidth >= MediaQuery.textScalerOf(context).scale(252);
          return Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final (label, amount) in rows)
                SizedBox(
                  width: paired
                      ? (size.maxWidth - Space.sm) / 2
                      : size.maxWidth,
                  child: Material(
                    color: theme.colorScheme.surface,
                    borderRadius: Space.control,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.md),
                      child: MergeSemantics(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: theme.textTheme.bodySmall),
                            Text(amount, style: theme.textTheme.titleMedium),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
