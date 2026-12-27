part of 'reading_hub.dart';

/// The snapshot supplies month boundaries and totals, newest month first.
/// Browsing only changes the visible range of the existing daily series.
class _JourneyCalendar extends StatefulWidget {
  const _JourneyCalendar({required this.months, required this.days});

  final List<ReadingMonth> months;
  final List<ReadingDay> days;

  @override
  State<_JourneyCalendar> createState() => _JourneyCalendarState();
}

class _JourneyCalendarState extends State<_JourneyCalendar> {
  int _offset = 0;
  bool _show = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final locale = MaterialLocalizations.of(context);
    final index = _offset.clamp(0, widget.months.length - 1);
    final month = widget.months[index];
    final first = widget.days[month.firstIndex].day;
    const target = BoxConstraints.tightFor(
      width: Space.target,
      height: Space.target,
    );
    return _Section(
      title: s.journeyMonths,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                key: const Key('journey-previous-month'),
                constraints: target,
                tooltip: locale.previousMonthTooltip,
                onPressed: index + 1 < widget.months.length
                    ? () => setState(() => _offset = index + 1)
                    : null,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    locale.formatMonthYear(civilDate(first)),
                    style: Theme.of(context).textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              IconButton(
                key: const Key('journey-next-month'),
                constraints: target,
                tooltip: locale.nextMonthTooltip,
                onPressed: index > 0
                    ? () => setState(() => _offset = index - 1)
                    : null,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
          const SizedBox(height: Space.sm),
          _Metrics(
            columns: 3,
            items: [
              (
                icon: Icons.calendar_today_rounded,
                label: s.insightActiveDays,
                value: s.formatNumber(month.activeDays),
              ),
              (
                icon: Icons.menu_book_rounded,
                label: s.chapters,
                value: s.formatNumber(month.chapters),
              ),
              (
                icon: Icons.check_circle_outline_rounded,
                label: s.books,
                value: s.formatNumber(month.books),
              ),
            ],
          ),
          for (final (label, value) in [
            (s.statsTotalTime, month.seconds),
            (s.insightListening, month.listeningSeconds),
          ]) ...[
            const SizedBox(height: Space.sm),
            MergeSemantics(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: Space.sm,
                children: [Text(label), Text(s.insightDuration(value))],
              ),
            ),
          ],
          const SizedBox(height: Space.md),
          Semantics(
            expanded: _show,
            child: TextButton.icon(
              key: const Key('journey-calendar-toggle'),
              style: TextButton.styleFrom(
                minimumSize: const Size(Space.target, Space.target),
              ),
              onPressed: () => setState(() => _show = !_show),
              icon: Icon(
                _show
                    ? Icons.expand_less_rounded
                    : Icons.calendar_month_rounded,
              ),
              label: Text(s.journeyCalendar),
            ),
          ),
          if (_show)
            _MonthGrid(
              key: ValueKey(first),
              days: widget.days.sublist(
                month.firstIndex,
                month.firstIndex + month.dayCount,
              ),
            ),
        ],
      ),
    );
  }
}

class _MonthGrid extends StatefulWidget {
  const _MonthGrid({required super.key, required this.days});
  final List<ReadingDay> days;

  @override
  State<_MonthGrid> createState() => _MonthGridState();
}

class _MonthGridState extends State<_MonthGrid> {
  int? _selection;

  @override
  Widget build(BuildContext context) {
    final days = widget.days;
    final s = context.l10n;
    final locale = MaterialLocalizations.of(context);
    final first = locale.firstDayOfWeekIndex;
    final padding = (civilDate(days.first.day).weekday - first) % 7;
    final selected = _selection ?? days.length - 1;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scaled = MediaQuery.textScalerOf(context).scale(24) + Space.md;
    final side = scaled < Space.target ? Space.target : scaled;
    var peak = 1;
    for (final day in days) {
      if (day.seconds > peak) peak = day.seconds;
    }
    String total(ReadingDay day) => s.insightActivityDate(
      locale.formatFullDate(civilDate(day.day)),
      day.sessions == 0 && day.seconds == 0
          ? s.insightNoActivity
          : s.insightDuration(day.seconds),
    );
    Widget cell(int i) {
      if (i < 0 || i >= days.length) return const SizedBox.shrink();
      final day = days[i];
      final active = day.seconds > 0;
      final strength = day.seconds / peak;
      return Semantics(
        label: total(day),
        button: true,
        selected: i == selected,
        child: InkWell(
          key: ValueKey(('journey-day', day.day)),
          borderRadius: Space.control,
          onTap: () {
            if (i != selected) setState(() => _selection = i);
          },
          child: ExcludeSemantics(
            child: Ink(
              decoration: BoxDecoration(
                borderRadius: Space.control,
                border: i == selected
                    ? Border.all(color: colors.primary, width: 2)
                    : null,
                color: active
                    ? Color.lerp(
                        colors.surface,
                        colors.primaryContainer,
                        .25 + .75 * strength,
                      )
                    : null,
              ),
              padding: const EdgeInsets.symmetric(horizontal: Space.xs),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    locale.formatDecimal(civilDate(day.day).day),
                    style: theme.textTheme.labelLarge,
                  ),
                  const SizedBox(height: Space.xs),
                  if (active)
                    _ProgressStrip(
                      current: day.seconds,
                      target: peak,
                      color: colors.primary,
                      track: colors.surface,
                      height: 4,
                    )
                  else
                    const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(s.journeyHeatHint, style: theme.textTheme.bodySmall),
        const SizedBox(height: Space.md),
        // Keep seven columns and full hit targets, even at large text scales.
        LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: constraints.maxWidth < side * 7
                  ? side * 7
                  : constraints.maxWidth,
              child: Column(
                children: [
                  ExcludeSemantics(
                    child: Row(
                      children: [
                        for (var i = 0; i < 7; i++)
                          Expanded(
                            child: Text(
                              locale.narrowWeekdays[(i + first) % 7],
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Space.xs),
                  for (var start = -padding; start < days.length; start += 7)
                    Row(
                      children: [
                        for (var i = start; i < start + 7; i++)
                          Expanded(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(minHeight: side),
                              child: cell(i),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: Space.md),
        Semantics(
          liveRegion: true,
          child: Text(total(days[selected]), textAlign: TextAlign.center),
        ),
      ],
    );
  }
}
