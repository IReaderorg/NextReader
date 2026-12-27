part of 'reading_hub.dart';

bool _journeyAllowed(BuildContext context) {
  final preferences = ReadingScope.maybeOf(context);
  final security = SecurityScope.maybeOf(context);
  return preferences != null &&
      preferences.trackReading &&
      preferences.showReadingJourney &&
      !preferences.incognito &&
      security?.sealed != true &&
      security?.session.adultLocked != true;
}

class _ReadingJourney extends StatefulWidget {
  const _ReadingJourney({
    required super.key,
    required this.value,
    required this.profile,
    required this.journey,
  });

  final ReadingStatistics value;
  final ReadingInsights profile;
  final ReadingJourney journey;

  @override
  State<_ReadingJourney> createState() => _ReadingJourneyState();
}

class _ReadingJourneyState extends State<_ReadingJourney>
    with AutomaticKeepAliveClientMixin {
  bool _expanded = false;
  bool _choosing = false;
  bool _saving = false;

  @override
  bool get wantKeepAlive => _expanded || _choosing || _saving;

  void _change(VoidCallback change) {
    setState(change);
    updateKeepAlive();
  }

  bool _unlocked(MiraAccessory item) =>
      item == MiraAccessory.none ||
      widget.journey.accessories[item.name]?.unlocked == true;

  Future<void> _wear(MiraAccessory item) async {
    if (!mounted ||
        _saving ||
        !_choosing ||
        !_journeyAllowed(context) ||
        ModalRoute.isCurrentOf(context) != true ||
        !_unlocked(item)) {
      return;
    }
    final settings = ReadingScope.maybeOf(context);
    if (settings == null ||
        !settings.showMira ||
        settings.miraAccessory == item.name) {
      return;
    }
    _change(() => _saving = true);
    try {
      await savePreference(
        context,
        () => settings.update(miraAccessory: item.name),
      );
    } finally {
      if (mounted) _change(() => _saving = false);
    }
  }

  Widget _companion(AppStrings s, String preference) {
    // A reset or restored profile can remove a badge. Never put it back
    // merely because an accessory name is still saved on this device.
    final selected =
        MiraAccessory.values
            .where((item) => item.name == preference && _unlocked(item))
            .firstOrNull ??
        MiraAccessory.none;
    final celebrating =
        widget.profile.buddy == ReadingPrompt.goalReached ||
        widget.profile.buddy == ReadingPrompt.goalStreak ||
        widget.journey.weekly.achieved ||
        widget.journey.monthly.achieved;
    final pose = selected == MiraAccessory.crown
        ? MiraPose.crowned
        : celebrating && selected == MiraAccessory.none
        ? MiraPose.celebrating
        : MiraPose.reading;
    String label(MiraAccessory item) => switch (item) {
      MiraAccessory.none => s.journeyNone,
      MiraAccessory.spectacles => s.journeySpectacles,
      MiraAccessory.scarf => s.journeyScarf,
      MiraAccessory.crown => s.journeyCrown,
    };
    return Column(
      children: [
        Semantics(
          container: true,
          image: true,
          excludeSemantics: true,
          label: selected == MiraAccessory.none
              ? s.journeyMira
              : s.journeyWearing(label(selected)),
          child: Mira(pose: pose, accessory: selected, size: 96),
        ),
        Semantics(
          expanded: _choosing,
          child: TextButton.icon(
            key: const Key('journey-accessories'),
            style: TextButton.styleFrom(
              minimumSize: const Size(Space.target, Space.target),
            ),
            onPressed: _saving
                ? null
                : () => _change(() => _choosing = !_choosing),
            icon: Icon(
              _choosing ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            ),
            label: Text(s.journeyAccessories),
          ),
        ),
        if (_choosing) ...[
          if (_saving) const LoadingBar(),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            alignment: WrapAlignment.center,
            children: [
              for (final item in MiraAccessory.values)
                if (_unlocked(item))
                  ChoiceChip(
                    key: ValueKey(('journey-wear', item.name)),
                    selected: selected == item,
                    showCheckmark: true,
                    label: Text(label(item)),
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    visualDensity: VisualDensity.standard,
                    onSelected:
                        _saving ||
                            (item == MiraAccessory.none &&
                                preference == item.name)
                        ? null
                        : (wear) => _wear(wear ? item : MiraAccessory.none),
                  ),
            ],
          ),
          for (final item in MiraAccessory.values)
            if (widget.journey.accessories[item.name] case final badge?
                when !badge.unlocked)
              ActionTile(
                key: ValueKey(('journey-locked', item.name)),
                icon: Icons.lock_outline_rounded,
                title: label(item),
                subtitle: s.badgeLabels(badge).$2,
                showChevron: false,
                onTap: null,
              ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final settings = ReadingScope.maybeOf(context);
    final s = context.l10n;
    final journey = widget.journey;
    final best = journey.bestDay;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ReadingBuddyCard(
          value: widget.value,
          profile: widget.profile,
          companion: settings != null && settings.showMira
              ? _companion(s, settings.miraAccessory)
              : null,
        ),
        const SizedBox(height: Space.md),
        SettingsGroup(
          children: [
            ExpansionTile(
              key: const Key('reading-journey'),
              title: Text(s.journeyTitle),
              subtitle: Text(s.journeySummary),
              shape: const Border(),
              collapsedShape: const Border(),
              expansionAnimationStyle: activeMotion(context)
                  ? null
                  : AnimationStyle.noAnimation,
              onExpansionChanged: (open) {
                // ExpansionTile owns the visual change. Only retention changes
                // here, so leave the companion and its controls alone.
                _expanded = open;
                updateKeepAlive();
              },
              children: [
                _JourneyChallenges(
                  journey: journey,
                  dailyMinutes: widget.value.goals.dailyMinutes,
                ),
                _Section(
                  title: s.journeyRecords,
                  child: best == null
                      ? Text(s.insightNoSessions)
                      : _Metrics(
                          columns: 3,
                          items: [
                            (
                              icon: Icons.calendar_today_rounded,
                              label: s.journeyBestDay(
                                MaterialLocalizations.of(context)
                                    .formatFullDate(civilDate(best)),
                              ),
                              value: s.insightDuration(journey.bestDaySeconds),
                            ),
                            (
                              icon: Icons.timer_outlined,
                              label: s.journeyLongestSession,
                              value: s.insightDuration(
                                journey.longestSessionSeconds,
                              ),
                            ),
                            (
                              icon: Icons.local_fire_department_rounded,
                              label: s.longestStreak,
                              value: s.insightDays(widget.value.longestStreak),
                            ),
                          ],
                        ),
                ),
                _JourneyCalendar(
                  months: journey.months,
                  days: widget.value.days,
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class _JourneyChallenges extends StatelessWidget {
  const _JourneyChallenges({required this.journey, required this.dailyMinutes});
  final ReadingJourney journey;
  final int dailyMinutes;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _Section(
      title: s.journeyChallenges,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            dailyMinutes == 0
                ? s.journeyAnyDay
                : s.journeyGoalDay(s.insightDuration(dailyMinutes * 60)),
          ),
          for (final (period, challenge) in [
            (s.weekly, journey.weekly),
            (s.monthly, journey.monthly),
          ]) ...[
            const SizedBox(height: Space.lg),
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: Space.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(period, style: theme.textTheme.titleSmall),
                      if (challenge.achieved)
                        Icon(
                          Icons.check_circle_rounded,
                          color: colors.primary,
                          semanticLabel: s.goalReached,
                        ),
                    ],
                  ),
                  Text(
                    s.insightGoalStatus(
                      s.insightDays(challenge.days),
                      s.insightDays(challenge.target),
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: Space.sm),
                  ExcludeSemantics(
                    child: _ProgressStrip(
                      current: challenge.days,
                      target: challenge.target,
                      color: colors.primary,
                      track: colors.surfaceContainerHighest,
                      height: 6,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
