part of 'reading_hub.dart';

/// Bound to the selected day, library snapshot and unlocked session by the
/// activity card. Changing the selection never schedules a second query.
class _DayHours extends StatefulWidget {
  const _DayHours({super.key, required this.day, required this.repository});

  final int day;
  final DetailedReadingStats repository;

  @override
  State<_DayHours> createState() => _DayHoursState();
}

class _DayHoursState extends State<_DayHours> {
  List<ReadingHour>? _rows;
  bool _expanded = false;
  bool _loading = false;
  bool _failed = false;

  Future<void> _open() async {
    if (!mounted ||
        ModalRoute.isCurrentOf(context) != true ||
        SecurityScope.maybeOf(context)?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito == true) {
      return;
    }
    // The parent replaces this state on day, snapshot or session changes.
    // Reopening a successful read must not trigger another clock checkpoint.
    if (_loading || _rows != null) {
      setState(() => _expanded = true);
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    setState(() {
      _expanded = true;
      _loading = true;
      _failed = false;
      _rows = null;
    });
    List<ReadingHour>? rows;
    var failed = false;
    try {
      rows = await widget.repository.readingHours(widget.day);
    } catch (_) {
      failed = true;
    }
    if (!mounted) return;
    final current =
        identical(SecurityScope.maybeOf(context), security) &&
        security?.coverSession == session &&
        security?.sealed != true &&
        ReadingScope.maybeOf(context)?.incognito != true &&
        ModalRoute.isCurrentOf(context) == true;
    setState(() {
      _loading = false;
      _expanded = _expanded && current;
      _failed = _expanded && failed;
      _rows = _expanded ? rows : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: _expanded,
          child: TextButton.icon(
            onPressed: _expanded
                ? () => setState(() => _expanded = false)
                : _open,
            icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
            label: Text(strings.readingHoursTitle),
          ),
        ),
        if (_expanded) _result(context),
      ],
    );
  }

  Widget _result(BuildContext context) {
    final strings = context.l10n;
    if (_loading) return const LoadingBar();
    if (_failed) {
      return Wrap(
        spacing: Space.sm,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Semantics(liveRegion: true, child: Text(strings.insightLoadFailed)),
          TextButton(onPressed: _open, child: Text(strings.retry)),
        ],
      );
    }
    final rows = _rows;
    if (rows == null || rows.isEmpty) {
      return Semantics(
        liveRegion: true,
        child: Text(
          rows == null
              ? strings.readingHoursUnavailable
              : strings.insightNoActivity,
          textAlign: TextAlign.center,
        ),
      );
    }
    final theme = Theme.of(context);
    final material = MaterialLocalizations.of(context);
    final clock24 = MediaQuery.alwaysUse24HourFormatOf(context);
    String label(int? hour) => hour == null
        ? strings.readingHoursUnknown
        : material.formatTimeOfDay(
            TimeOfDay(hour: hour, minute: 0),
            alwaysUse24HourFormat: clock24,
          );
    // At most 24 populated start hours and one group with no recorded hour.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(strings.readingHoursHint, style: theme.textTheme.bodySmall),
        for (final row in rows) ...[
          const Divider(),
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: Space.md,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      label(row.localHour),
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      strings.readingHoursSessions(row.sessions),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
                Text(
                  strings.readingHoursTimes(row.readingMs, row.listeningMs),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
