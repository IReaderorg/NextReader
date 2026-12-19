import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/open_book.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/achievements.dart';
import '../domain/quotes.dart';
import '../domain/reading_profile.dart';
import '../domain/statistics.dart';
import '../reading_activity.dart';
import 'quotes_page.dart';

part 'activity.dart';
part 'goals.dart';
part 'summary.dart';

Future<void> showReadingHub(
  BuildContext context, {
  required StatisticsRepository repository,
  QuoteRepository? quotes,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) =>
        ReadingHub(repository: repository, quotes: quotes ?? quoteRepository),
  ),
);

class ReadingHub extends StatefulWidget {
  const ReadingHub({super.key, required this.repository, this.quotes});
  final StatisticsRepository repository;
  final QuoteRepository? quotes;
  @override
  State<ReadingHub> createState() => _ReadingHubState();
}

class _ReadingHubState extends State<ReadingHub> {
  late final AppLifecycleListener _lifecycle;
  int _revision = 0;
  ReadingStatistics? _value;
  int _quoteRevision = 0;
  int? _quoteCount;
  bool _quoteFailed = false;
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

  @override
  void didUpdateWidget(ReadingHub oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.quotes != widget.quotes) {
      _quoteCount = null;
      _quoteFailed = false;
      unawaited(_loadQuoteCount());
    }
  }

  Future<void> _loadQuoteCount() async {
    final revision = ++_quoteRevision;
    final quotes = widget.quotes;
    if (quotes == null) return;
    try {
      final count = await quotes.count();
      if (!mounted || revision != _quoteRevision) return;
      setState(() {
        _quoteCount = count;
        _quoteFailed = false;
      });
    } catch (_) {
      if (mounted && revision == _quoteRevision) {
        setState(() => _quoteFailed = true);
      }
    }
  }

  Future<void> _load() async {
    final revision = ++_revision;
    unawaited(_loadQuoteCount());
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
                _ReadingBuddyCard(value: data),
                const SizedBox(height: Space.lg),
                _Summary(value: data),
                const SizedBox(height: Space.lg),
                _Goals(value: data, onEdit: _goals),
                const SizedBox(height: Space.lg),
                if (data.days.isNotEmpty) ...[
                  _Activity(key: ValueKey(data.today), days: data.days),
                  const SizedBox(height: Space.lg),
                ],
                _ReadingMixCard(value: data),
                const SizedBox(height: Space.lg),
                _Details(value: data),
                const SizedBox(height: Space.lg),
                _BadgesSection(value: data),
                if (widget.quotes != null) ...[
                  const SizedBox(height: Space.lg),
                  _Section(
                    title: context.l10n.quoteSaved,
                    action: TextButton.icon(
                      onPressed: () async {
                        await showQuotesPage(
                          context,
                          repository: widget.quotes!,
                        );
                        if (mounted) await _loadQuoteCount();
                      },
                      icon: const Icon(Icons.format_quote_rounded),
                      label: Text(context.l10n.open),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_quoteFailed)
                          Row(
                            children: [
                              Expanded(
                                child: Text(context.l10n.quoteCountFailed),
                              ),
                              TextButton(
                                onPressed: _loadQuoteCount,
                                child: Text(context.l10n.retry),
                              ),
                            ],
                          )
                        else if (_quoteCount case final count?)
                          Text(
                            count == 0
                                ? context.l10n.quoteHubHint
                                : context.l10n.quoteCount(count),
                            style: Theme.of(context).textTheme.bodyMedium,
                          )
                        else
                          const LinearProgressIndicator(),
                        const SizedBox(height: Space.sm),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FilledButton.tonalIcon(
                            onPressed: () async {
                              if (await showQuoteEditor(
                                    context,
                                    repository: widget.quotes!,
                                  ) &&
                                  mounted) {
                                await _loadQuoteCount();
                              }
                            },
                            icon: const Icon(Icons.add_rounded),
                            label: Text(context.l10n.quoteNew),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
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

class _BadgesSection extends StatelessWidget {
  const _BadgesSection({required this.value});
  final ReadingStatistics value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final badges = evaluateBadges(value);
    final unlocked = badges.where((b) => b.unlocked).length;
    return _Section(
      title: 'Reading badges',
      action: Text(
        '$unlocked / ${badges.length}',
        style: theme.textTheme.labelLarge?.copyWith(color: colors.primary),
      ),
      child: Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        children: [
          for (final badge in badges)
            SizedBox(
              width: 196,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: badge.unlocked
                      ? colors.primaryContainer.withValues(alpha: 0.65)
                      : colors.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(Space.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            badge.unlocked
                                ? Icons.workspace_premium_rounded
                                : Icons.lock_outline_rounded,
                            size: 18,
                            color: badge.unlocked
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              badge.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        badge.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: Space.pill,
                        child: SizedBox(
                          height: 5,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.outlineVariant.withValues(
                                alpha: 0.45,
                              ),
                            ),
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: FractionallySizedBox(
                                widthFactor: badge.progress,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: badge.unlocked
                                        ? colors.primary
                                        : colors.secondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${badge.clampedCurrent}/${badge.target} ${badge.unit}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ReadingBuddyCard extends StatelessWidget {
  const _ReadingBuddyCard({required this.value});
  final ReadingStatistics value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final profile = buildReadingProfile(value);
    return Material(
      color: colors.primaryContainer.withValues(alpha: .42),
      borderRadius: Space.card,
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  child: const Icon(Icons.auto_awesome_rounded, size: 24),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Level ${profile.level} · ${profile.rankTitle}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${profile.xp} XP · ${profile.unlockedBadges}/${profile.totalBadges} badges',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: 'Share reading profile',
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  onPressed: () => copyText(
                    context,
                    profile.formatShareSummary(value),
                    success: 'Reading profile copied.',
                  ),
                ),
              ],
            ),
            const SizedBox(height: Space.md),
            ClipRRect(
              borderRadius: Space.pill,
              child: SizedBox(
                height: 7,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surface.withValues(alpha: .55),
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FractionallySizedBox(
                      widthFactor: profile.levelProgress,
                      child: ColoredBox(color: colors.primary),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: Space.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.pets_rounded, size: 16, color: colors.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Reading Buddy: ${profile.buddyMessage}',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ReadingMixCard extends StatelessWidget {
  const _ReadingMixCard({required this.value});
  final ReadingStatistics value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final profile = buildReadingProfile(value);
    final visualPct = (profile.visualShare * 100).round();
    final listeningPct = 100 - visualPct;
    final activeDays = value.activeDays;
    final avgSeconds = activeDays > 0 ? value.totalSeconds ~/ activeDays : 0;

    return _Section(
      title: 'Reading & listening mix',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: Space.pill,
            child: SizedBox(
              height: 12,
              child: Row(
                children: [
                  if (visualPct > 0)
                    Expanded(
                      flex: visualPct,
                      child: ColoredBox(color: colors.primary),
                    ),
                  if (listeningPct > 0)
                    Expanded(
                      flex: listeningPct,
                      child: ColoredBox(color: colors.tertiary),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.lg,
            runSpacing: Space.sm,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.menu_book_rounded,
                    size: 16,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Reading $visualPct% (${_time(profile.visualSeconds)})',
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.headphones_rounded,
                    size: 16,
                    color: colors.tertiary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Listening $listeningPct% (${_time(profile.listeningSeconds)})',
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.speed_rounded,
                    size: 16,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Flexible(child: Text('Avg/active day: ${_time(avgSeconds)}')),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
