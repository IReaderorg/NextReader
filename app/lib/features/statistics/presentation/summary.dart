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

class _Metrics extends StatelessWidget {
  const _Metrics({required this.items, required this.columns});
  final List<_Metric> items;
  final int columns;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accents = [scheme.primary, scheme.secondary, scheme.tertiary];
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
                  color: Color.alphaBlend(
                    accents[i].withValues(alpha: .10),
                    scheme.surface,
                  ),
                  borderRadius: Space.card,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.sm,
                      vertical: Space.lg,
                    ),
                    child: MergeSemantics(
                      child: Column(
                        children: [
                          Icon(item.icon, color: accents[i]),
                          const SizedBox(height: Space.sm),
                          Text(
                            item.value,
                            style: theme.textTheme.titleLarge,
                            textAlign: TextAlign.center,
                          ),
                          Text(
                            item.label,
                            style: theme.textTheme.bodySmall,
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
      if (value.insights case final profile?)
        (strings.reading, strings.insightDuration(profile.visualSeconds)),
      (
        strings.insightListening,
        strings.insightDuration(
          value.insights?.listeningSeconds ?? value.listeningSeconds,
        ),
      ),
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
          strings.insightDailyAverage,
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
            : _date(context, value.lastDay!),
      ),
    ];
    return _Section(
      title: context.l10n.statistics,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (label, amount)) in rows.indexed) ...[
            if (i > 0) const Divider(height: Space.xl),
            MergeSemantics(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: Space.md,
                children: [
                  Text(label, style: theme.textTheme.bodyMedium),
                  Text(amount, style: theme.textTheme.titleMedium),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
