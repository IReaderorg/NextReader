part of 'reading_hub.dart';

extension _PeriodLabel on GoalPeriod {
  String label(BuildContext context) => switch (this) {
    GoalPeriod.daily => context.l10n.daily,
    GoalPeriod.weekly => context.l10n.weekly,
    GoalPeriod.monthly => context.l10n.monthly,
  };
}

class _Goals extends StatelessWidget {
  const _Goals({required this.value, required this.onEdit});
  final ReadingStatistics value;
  final ValueChanged<GoalPeriod?> onEdit;
  @override
  Widget build(BuildContext context) => _Section(
    title: context.l10n.readingGoals,
    action: IconButton(
      tooltip: context.l10n.insightEditGoals,
      onPressed: () => onEdit(null),
      icon: const Icon(Icons.edit_outlined),
    ),
    child: Column(
      children: [
        for (final period in GoalPeriod.values) ...[
          if (period != GoalPeriod.daily) const SizedBox(height: Space.sm),
          _GoalRow(period: period, value: value, onEdit: () => onEdit(period)),
        ],
      ],
    ),
  );
}

class _GoalRow extends StatelessWidget {
  const _GoalRow({
    required this.period,
    required this.value,
    required this.onEdit,
  });
  final GoalPeriod period;
  final ReadingStatistics value;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final fraction = period.fraction(value);
    final theme = Theme.of(context);
    final target = period.minutes(value.goals) * 60;
    final actual = context.l10n.insightDuration(period.seconds(value));
    final status = fraction == null
        ? actual
        : context.l10n.insightGoalStatus(
            actual,
            context.l10n.insightDuration(target),
          );
    return Material(
      borderRadius: Space.control,
      color: theme.colorScheme.surface,
      child: InkWell(
        borderRadius: Space.control,
        onTap: onEdit,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      period.label(context),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  Icon(
                    fraction == null
                        ? Icons.add_rounded
                        : fraction >= 1
                        ? Icons.check_circle_rounded
                        : Icons.schedule_rounded,
                    color: theme.colorScheme.primary,
                    semanticLabel: fraction == 1
                        ? context.l10n.goalReached
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: Space.xs),
              Text(status, style: theme.textTheme.bodyMedium),
              if (fraction == null)
                Text(
                  context.l10n.tapToSetGoal,
                  style: theme.textTheme.bodySmall,
                ),
              if (fraction != null) ...[
                const SizedBox(height: Space.sm),
                LinearProgressIndicator(
                  value: fraction,
                  borderRadius: Space.pill,
                  semanticsLabel: period.label(context),
                  minHeight: 6,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GoalEditor extends StatefulWidget {
  const _GoalEditor({
    required this.goals,
    required this.read,
    required this.save,
    required this.focus,
    required this.current,
  });
  final ReadingGoals goals;
  final Future<ReadingGoals> Function() read;
  final SaveReadingGoals save;
  final GoalPeriod? focus;
  final bool Function() current;
  @override
  State<_GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<_GoalEditor> {
  late ReadingGoals _baseline = widget.goals;
  bool _reviewing = false;

  String _initial(GoalPeriod period) {
    final minutes = period.minutes(_baseline);
    return minutes == 0 ? '' : minutes.toString();
  }

  late final _fields = {
    for (final period in GoalPeriod.values)
      period: TextEditingController(text: _initial(period)),
  };
  final _focus = {for (final period in GoalPeriod.values) period: FocusNode()};
  bool _dirty = false;
  bool _saving = false;
  bool _saved = false;
  bool _failed = false;
  GoalPeriod? _invalid;
  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _hasEdits =>
      _fields.entries.any((e) => e.value.text != _initial(e.key));

  void _changed(GoalPeriod period) {
    setState(() {
      _dirty = _hasEdits;
      if (!_dirty) _reviewing = false;
      _failed = false;
      if (_invalid == period) _invalid = null;
    });
  }

  // The repository saves all three periods together. Refresh untouched
  // fields and leave overlapping edits available for explicit review.
  void _reviewChanges(ReadingGoals latest, {bool conflict = false}) {
    final previous = _baseline;
    _baseline = latest;
    for (final period in GoalPeriod.values) {
      final old = period.minutes(previous);
      if (old == period.minutes(latest)) continue;
      final field = _fields[period]!;
      if (field.text == (old == 0 ? '' : old.toString())) {
        field.text = _initial(period);
      }
    }
    _dirty = _hasEdits;
    _reviewing = conflict || _dirty;
    _saved = !_reviewing;
    _saving = false;
  }

  void _saveFailed() {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _failed = true;
    });
  }

  Future<void> _save() async {
    if (!mounted ||
        _saving ||
        _saved ||
        !_dirty ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    final incognito = reading?.incognito;
    final tracking = reading?.trackReading;
    bool current({bool reportFailure = true}) {
      if (mounted &&
          widget.current() &&
          identical(SecurityScope.maybeOf(context), security) &&
          security?.coverSession == session &&
          identical(ReadingScope.maybeOf(context), reading) &&
          reading?.incognito == incognito &&
          reading?.trackReading == tracking &&
          ModalRoute.isCurrentOf(context) == true) {
        return true;
      }
      if (reportFailure) _saveFailed();
      return false;
    }

    if (!current()) return;
    setState(() {
      _saving = true;
      _failed = false;
      _invalid = null;
    });
    try {
      final latest = await widget.read();
      if (!current()) return;
      if (latest != _baseline) {
        setState(() => _reviewChanges(latest));
        return;
      }
      final saved = await widget.save.replace(
        expected: latest,
        daily: _fields[GoalPeriod.daily]!.text,
        weekly: _fields[GoalPeriod.weekly]!.text,
        monthly: _fields[GoalPeriod.monthly]!.text,
      );
      if (saved) {
        if (mounted) setState(() => _saved = true);
        return;
      }
      // Another edit landed after the read. Keep typed fields intact and
      // require an explicit save even if the stored values changed back.
      if (!current()) return;
      final updated = await widget.read();
      if (!current()) return;
      setState(() => _reviewChanges(updated, conflict: true));
    } on GoalPeriod catch (period) {
      if (current()) {
        setState(() {
          _saving = false;
          _invalid = period;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (current(reportFailure: false) && !_saving && _invalid == period) {
            _focus[period]!.requestFocus();
          }
        });
      }
    } catch (_) {
      _saveFailed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StatisticsDraftGuard<bool>(
      dirty: _dirty,
      busy: _saving,
      savedResult: _saved ? true : null,
      child: SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      context.l10n.readingGoals,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: context.l10n.close,
                  onPressed: _saving ? null : () => Navigator.maybePop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: Space.sm),
            Text(context.l10n.insightGoalHint),
            if (_reviewing) ...[
              const SizedBox(height: Space.md),
              Semantics(
                liveRegion: true,
                child: Text(context.l10n.libraryCareGoalsChanged),
              ),
            ],
            for (final period in GoalPeriod.values) ...[
              const SizedBox(height: Space.lg),
              TextField(
                key: Key('goal-${period.name}'),
                controller: _fields[period],
                focusNode: _focus[period],
                autofocus: widget.focus == period,
                onChanged: (_) => _changed(period),
                onSubmitted: period == GoalPeriod.monthly
                    ? (_) => _save()
                    : null,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                textInputAction: period == GoalPeriod.monthly
                    ? TextInputAction.done
                    : TextInputAction.next,
                decoration: InputDecoration(
                  labelText: period.label(context),
                  hintText: context.l10n.formatNumber(0),
                  errorText: _invalid == period
                      ? context.l10n.insightGoalInvalid(0, period.maximum)
                      : null,
                  errorMaxLines: 4,
                ),
              ),
              if (_fields[period]!.text != _initial(period))
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _saving
                        ? null
                        : () {
                            _fields[period]!.text = _initial(period);
                            _changed(period);
                          },
                    icon: const Icon(Icons.undo_rounded),
                    label: Text(
                      context.l10n.libraryCareUseGoal(
                        period.minutes(_baseline),
                      ),
                    ),
                  ),
                ),
            ],
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: Space.md),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    context.l10n.insightGoalsFailed,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ),
            const SizedBox(height: Space.lg),
            if (_saving) const LoadingBar(),
            FilledButton(
              onPressed: _saving || !_dirty ? null : _save,
              child: Text(_failed ? context.l10n.retry : context.l10n.save),
            ),
          ],
        ),
      ),
    );
  }
}
