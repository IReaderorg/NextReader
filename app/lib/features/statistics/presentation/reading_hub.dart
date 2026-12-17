import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/open_book.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/statistics.dart';

part 'activity.dart';
part 'goals.dart';
part 'summary.dart';

Future<void> showReadingHub(
  BuildContext context, {
  required StatisticsRepository repository,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(builder: (_) => ReadingHub(repository: repository)),
);

class ReadingHub extends StatefulWidget {
  const ReadingHub({super.key, required this.repository});
  final StatisticsRepository repository;
  @override
  State<ReadingHub> createState() => _ReadingHubState();
}

class _ReadingHubState extends State<ReadingHub> {
  late final AppLifecycleListener _lifecycle;
  int _revision = 0;
  ReadingStatistics? _value;
  bool _failed = false;
  bool _resetting = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _load);
    unawaited(_load());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    try {
      final next = await widget.repository.readingStatistics(
        readingDay(DateTime.now()),
      );
      if (!mounted || revision != _revision) return;
      setState(() {
        _value = next;
        _failed = false;
      });
    } catch (_) {
      if (!mounted || revision != _revision) return;
      setState(() => _failed = true);
    }
  }

  Future<void> _goals() async {
    final data = _value;
    if (data == null || _resetting) return;
    final changed = await sheet<bool>(
      context,
      _GoalEditor(goals: data.goals, save: SaveReadingGoals(widget.repository)),
    );
    if (mounted && changed == true) await _load();
  }

  Future<void> _reset() async {
    if (_resetting || _value == null) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.resetStatisticsPrompt),
        content: const Text(
          'This clears recorded sessions, totals and streaks. Your books and reading goals stay in place.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.reset),
          ),
        ],
      ),
    );
    if (!mounted || approved != true) return;
    setState(() => _resetting = true);
    try {
      await widget.repository.clearReadingStatistics();
      if (mounted) await _load();
    } catch (_) {
      if (mounted) notify(context, 'Could not reset statistics. Try again.');
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  Widget _content() {
    final data = _value;
    if (_failed) {
      return EmptyPanel(
        title: 'Reading statistics unavailable',
        message: 'Could not load your reading history on this device.',
        action: FilledButton(onPressed: _load, child: Text(context.l10n.retry)),
      );
    }
    if (data == null) return const Center(child: CircularProgressIndicator());
    final wide = MediaQuery.sizeOf(context).width >= Space.rail;
    return RefreshIndicator(
      onRefresh: _load,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.symmetric(
          horizontal: wide ? Space.xl : Space.lg,
          vertical: Space.lg,
        ),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Space.rail),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Summary(value: data),
                const SizedBox(height: Space.lg),
                _Goals(value: data, onEdit: _goals),
                const SizedBox(height: Space.lg),
                if (data.days.isNotEmpty) ...[
                  _Activity(key: ValueKey(data.today), days: data.days),
                  const SizedBox(height: Space.lg),
                ],
                _Details(value: data),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        context.l10n.readingHub,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        IconButton(
          onPressed: _failed || _value == null || _resetting ? null : _reset,
          tooltip: context.l10n.resetStatistics,
          icon: const Icon(Icons.restart_alt_rounded),
        ),
      ],
    ),
    body: SafeArea(
      child: AbsorbPointer(absorbing: _resetting, child: _content()),
    ),
  );
}

String _time(int seconds) {
  if (seconds < 60) return '${seconds}s';
  final minutes = seconds ~/ 60;
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  if (hours == 0) return '${rest}m';
  if (rest == 0) return '${hours}h';
  return '${hours}h ${rest}m';
}

String _date(BuildContext context, int day) =>
    MaterialLocalizations.of(context).formatMediumDate(civilDate(day));

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.action});
  final String title;
  final Widget child;
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: Space.card,
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(title, style: theme.textTheme.titleLarge)),
                ?action,
              ],
            ),
            const SizedBox(height: Space.md),
            child,
          ],
        ),
      ),
    );
  }
}
