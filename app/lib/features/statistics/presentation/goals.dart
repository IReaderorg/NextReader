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
  final VoidCallback onEdit;
  @override
  Widget build(BuildContext context) => _Section(
    title: context.l10n.readingGoals,
    action: IconButton(
      tooltip: context.l10n.insightEditGoals,
      onPressed: onEdit,
      icon: const Icon(Icons.edit_outlined),
    ),
    child: Column(
      children: [
        for (final period in GoalPeriod.values) ...[
          if (period != GoalPeriod.daily) const SizedBox(height: Space.sm),
          _GoalRow(period: period, value: value, onEdit: onEdit),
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
    final status = fraction == null
        ? context.l10n.tapToSetGoal
        : context.l10n.insightGoalStatus(
            context.l10n.insightDuration(period.seconds(value)),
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
  const _GoalEditor({required this.goals, required this.save});
  final ReadingGoals goals;
  final SaveReadingGoals save;
  @override
  State<_GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<_GoalEditor> {
  late final _fields = {
    for (final period in GoalPeriod.values)
      period: TextEditingController(
        text: period.minutes(widget.goals) == 0
            ? ''
            : period.minutes(widget.goals).toString(),
      ),
  };
  bool _saving = false;
  bool _failed = false;
  GoalPeriod? _invalid;
  @override
  void dispose() {
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failed = false;
      _invalid = null;
    });
    try {
      await widget.save(
        daily: _fields[GoalPeriod.daily]!.text,
        weekly: _fields[GoalPeriod.weekly]!.text,
        monthly: _fields[GoalPeriod.monthly]!.text,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } on GoalPeriod catch (period) {
      if (mounted) {
        setState(() {
          _saving = false;
          _invalid = period;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_saving,
      child: SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(context.l10n.readingGoals, style: theme.textTheme.titleLarge),
            const SizedBox(height: Space.sm),
            Text(context.l10n.insightGoalHint),
            for (final period in GoalPeriod.values) ...[
              const SizedBox(height: Space.lg),
              TextField(
                key: Key('goal-${period.name}'),
                controller: _fields[period],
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
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(context.l10n.save),
            ),
          ],
        ),
      ),
    );
  }
}
