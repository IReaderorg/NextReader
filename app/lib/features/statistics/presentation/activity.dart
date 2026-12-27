part of 'reading_hub.dart';

class _Activity extends StatefulWidget {
  const _Activity({super.key, required this.days, this.details});
  final List<ReadingDay> days;
  final DetailedReadingStats? details;
  @override
  State<_Activity> createState() => _ActivityState();
}

/// Render only the visible days, with a full touch target per column. Moving
/// between groups uses the existing yearly snapshot without new store calls.
class _ActivityState extends State<_Activity> {
  int _offset = 0;
  int? _selection;

  void _move(int offset) => setState(() {
    _offset = offset;
    _selection = null;
  });

  Future<void> _pickDay() async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true) return;
    final session = security?.coverSession;
    final days = widget.days;
    final visible = (_selection ?? days.length - _offset - 1).clamp(
      0,
      days.length - 1,
    );
    final available = {for (final day in days) day.day};
    final date = await showDatePicker(
      context: context,
      firstDate: civilDate(days.first.day),
      lastDate: civilDate(days.last.day),
      initialDate: civilDate(days[visible].day),
      selectableDayPredicate: (day) => available.contains(readingDay(day)),
    );
    if (!mounted ||
        date == null ||
        !identical(days, widget.days) ||
        !identical(security, SecurityScope.maybeOf(context)) ||
        security?.coverSession != session ||
        security?.sealed == true ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final day = readingDay(date);
    final index = widget.days.indexWhere((item) => item.day == day);
    if (index < 0) return;
    setState(() {
      _selection = index;
      _offset = widget.days.length - index - 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locale = MaterialLocalizations.of(context);
    return _Section(
      title: context.l10n.readingActivity,
      action: widget.days.length < 2
          ? null
          : IconButton(
              tooltip: locale.datePickerHelpText,
              onPressed: _pickDay,
              icon: const Icon(Icons.calendar_month_outlined),
            ),
      child: LayoutBuilder(
        builder: (context, size) {
          final columns = (size.maxWidth / Space.target).floor().clamp(1, 7);
          final days = widget.days;
          var end = (days.length - _offset).clamp(1, days.length);
          if (_selection case final index?) {
            // Keep a picked date in view when the number of columns changes.
            end = end.clamp(
              columns.clamp(1, days.length),
              (index + columns).clamp(1, days.length),
            );
          }
          final start = (end - columns).clamp(0, end);
          final selection = (_selection ?? (end - 1)).clamp(start, end - 1);
          final selected = days[selection];
          final security = SecurityScope.maybeOf(context);
          var peak = 1;
          for (var i = start; i < end; i++) {
            if (days[i].seconds > peak) peak = days[i].seconds;
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    tooltip: context.l10n.insightEarlier,
                    onPressed: start == 0
                        ? null
                        : () => _move(days.length - start),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Expanded(
                    child: Text(
                      _date(context, selected.day),
                      style: theme.textTheme.titleMedium,
                      textAlign: TextAlign.center,
                    ),
                  ),
                  IconButton(
                    tooltip: context.l10n.insightLater,
                    onPressed: end == days.length
                        ? null
                        : () => _move(
                            (days.length - end - columns).clamp(
                              0,
                              days.length - 1,
                            ),
                          ),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
              const SizedBox(height: Space.sm),
              Row(
                children: [
                  for (var i = start; i < end; i++)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: i == selection,
                        label: context.l10n.insightActivityDate(
                          _date(context, days[i].day),
                          context.l10n.insightDuration(days[i].seconds),
                        ),
                        child: InkWell(
                          borderRadius: Space.control,
                          onTap: () {
                            if (i != selection) setState(() => _selection = i);
                          },
                          child: ExcludeSemantics(
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 86,
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: Container(
                                      width: Space.lg,
                                      height:
                                          Space.xs +
                                          78 * (days[i].seconds / peak),
                                      decoration: BoxDecoration(
                                        borderRadius: Space.pill,
                                        color: days[i].seconds == 0
                                            ? theme.colorScheme.outlineVariant
                                            : i == selection
                                            ? theme.colorScheme.primary
                                            : theme
                                                  .colorScheme
                                                  .secondaryContainer,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: Space.sm),
                                Text(
                                  locale.narrowWeekdays[civilDate(days[i].day)
                                          .weekday %
                                      7],
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: i == selection
                                        ? theme.colorScheme.primary
                                        : theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: Space.lg),
              Semantics(
                liveRegion: true,
                child: Text(
                  selected.seconds == 0 && selected.sessions == 0
                      ? context.l10n.insightNoActivity
                      : context.l10n.insightActivityTotal(
                          context.l10n.insightDuration(selected.seconds),
                          context.l10n.insightDuration(
                            selected.listeningSeconds,
                          ),
                          context.l10n.appHomeChapters(selected.chapters),
                        ),
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ),
              if (widget.details case final details?)
                _DayHours(
                  key: ValueKey((
                    widget.days,
                    selected.day,
                    details,
                    security,
                    security?.coverSession,
                  )),
                  day: selected.day,
                  repository: details,
                ),
            ],
          );
        },
      ),
    );
  }
}
