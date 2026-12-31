import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/mira.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart' show CountBadge, HomeToolbar;
import '../../../design/open_book.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../preferences/presentation/reader_controls.dart'
    show savePreference;
import '../domain/quotes.dart';
import '../../security/security_controller.dart';
import '../domain/reading_clock.dart';
import '../domain/statistics.dart';
import '../reading_activity.dart';
import 'draft_guard.dart';
import 'quotes_page.dart';

part 'activity.dart';
part 'day_hours.dart';
part 'goals.dart';
part 'journey.dart';
part 'journey_calendar.dart';
part 'reading_insights.dart';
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
  StreamSubscription<void>? _syncSub;
  int _revision = 0;
  ReadingStatistics? _value;
  int _quoteRevision = 0;
  int? _quoteCount;
  bool _quoteFailed = false;
  bool _failed = false;
  Object? _resetRequest;
  bool get _resetting => _resetRequest != null;
  Object? _privacy;
  int _session = 0;
  bool _hidden = false;
  bool _sealed = true;
  bool _syncStale = false;
  bool _routeCurrent = false;
  ModalRoute<dynamic>? _confirmation;

  bool get _canOpen =>
      mounted &&
      !_hidden &&
      !_resetting &&
      SecurityScope.maybeOf(context)?.sealed != true &&
      ModalRoute.isCurrentOf(context) == true;

  DetailedReadingStats? get _details => switch (widget.repository) {
    final DetailedReadingStats repository => repository,
    _ => null,
  };

  void _dismissReview(ModalRoute<dynamic> route) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _invalidateReview() {
    ++_session;
    if (_confirmation case final route?) _dismissReview(route);
    _confirmation = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final preferences = ReadingScope.maybeOf(context);
    final scope = (
      security,
      security?.coverSession,
      security?.sealed,
      preferences,
      preferences?.incognito,
      preferences?.trackReading,
      security?.session.adultLocked,
    );
    if (_privacy != scope) {
      _privacy = scope;
      _invalidateReview();
    }
    final sealed = security?.sealed == true;
    final currentRoute = ModalRoute.isCurrentOf(context) == true;
    final returnedToRoute = currentRoute && !_routeCurrent;
    _routeCurrent = currentRoute;
    if (_sealed != sealed) {
      _sealed = sealed;
      if (sealed) {
        // Neither a snapshot nor a late count may cross a locked session.
        ++_revision;
        ++_quoteRevision;
        _value = null;
        _quoteCount = null;
        _failed = false;
        _quoteFailed = false;
        _syncStale = false;
      } else if (!_resetting) {
        _syncStale = false;
        unawaited(_load());
      }
      return;
    }
    if (returnedToRoute && _syncStale && !_hidden && !_sealed && !_resetting) {
      _syncStale = false;
      unawaited(_load());
    }
  }

  void _onCloudStatisticsSynced() {
    if (!mounted || _sealed || _resetting) return;
    if (!_hidden && ModalRoute.isCurrentOf(context) == true) {
      _syncStale = false;
      unawaited(_load());
    } else {
      _syncStale = true;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncSub = statisticsSyncEvents.listen((_) => _onCloudStatisticsSynced());
    final state = WidgetsBinding.instance.lifecycleState;
    _hidden =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (!mounted || _hidden) return;
        _invalidateReview();
        setState(() => _hidden = true);
      },
      onResume: () {
        if (!mounted) return;
        if (_hidden) setState(() => _hidden = false);
        if (!_resetting &&
            (_value == null || ModalRoute.isCurrentOf(context) == true)) {
          unawaited(_load());
        }
      },
    );
  }

  @override
  void dispose() {
    unawaited(_syncSub?.cancel());
    _invalidateReview();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ReadingHub oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, widget.repository)) {
      _invalidateReview();
      _value = null;
      _failed = false;
      _resetRequest = null;
      _quoteCount = null;
      _quoteFailed = false;
      unawaited(_load());
    } else if (!identical(oldWidget.quotes, widget.quotes)) {
      _quoteCount = null;
      _quoteFailed = false;
      unawaited(_loadQuoteCount());
    }
  }

  Future<void> _loadQuoteCount() async {
    if (_hidden || _sealed) return;
    final revision = ++_quoteRevision;
    final quotes = widget.quotes;
    if (quotes == null) return;
    try {
      final count = await quotes.count();
      if (!mounted || revision != _quoteRevision) return;
      if (_quoteCount == count && !_quoteFailed) return;
      setState(() {
        _quoteCount = count;
        _quoteFailed = false;
      });
    } catch (_) {
      if (mounted && revision == _quoteRevision && !_quoteFailed) {
        setState(() => _quoteFailed = true);
      }
    }
  }

  Future<void> _load() async {
    if (_hidden || _sealed) return;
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

  Future<void> _quotes() async {
    final repository = widget.quotes;
    if (repository == null || !_canOpen) return;
    await showQuotesPage(context, repository: repository);
    if (_canOpen && identical(widget.quotes, repository)) await _load();
  }

  Future<void> _newQuote() async {
    final repository = widget.quotes;
    if (repository == null || !_canOpen) return;
    final saved = await showQuoteEditor(context, repository: repository);
    if (saved && _canOpen && identical(widget.quotes, repository)) {
      await _load();
    }
  }

  Future<void> _goals(GoalPeriod? focus) async {
    final data = _value;
    if (data == null || !_canOpen) return;
    final repository = widget.repository;
    final security = SecurityScope.maybeOf(context);
    final page = ModalRoute.of(context);
    bool current() =>
        mounted &&
        !_hidden &&
        !_resetting &&
        page?.isActive == true &&
        identical(widget.repository, repository) &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.sealed != true;
    if (!current()) return;
    var changedElsewhere = false;
    final changed = await sheet<bool>(
      context,
      _GoalEditor(
        goals: data.goals,
        focus: focus,
        current: current,
        read: () async {
          final latest = await repository.readingStatistics(
            readingDay(DateTime.now()),
          );
          changedElsewhere = changedElsewhere || latest.goals != data.goals;
          return latest.goals;
        },
        save: repository.goalWriter,
      ),
      enableDrag: false,
    );
    if (_canOpen &&
        identical(widget.repository, repository) &&
        (changed == true || changedElsewhere)) {
      await _load();
    }
  }

  Future<void> _reset() async {
    if (!_canOpen || _failed || _value == null) return;
    final repository = widget.repository;
    final details = _details;
    final generation = _session;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final incognito = ReadingScope.maybeOf(context)?.incognito;
    bool current() =>
        mounted &&
        generation == _session &&
        identical(widget.repository, repository) &&
        identical(SecurityScope.maybeOf(context), security) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        ReadingScope.maybeOf(context)?.incognito == incognito &&
        ModalRoute.isCurrentOf(context) == true;
    if (!current()) return;
    final request = Object();
    setState(() => _resetRequest = request);
    try {
      final plan = await details?.reviewReset();
      if (!mounted || !current()) return;
      final labels = context.l10n;
      final approved = await confirmReaderAction(
        context,
        labels.resetStatisticsPrompt,
        plan == null
            ? labels.insightResetDetail
            : labels.readingHoursResetReview(
                plan.sessions,
                plan.activeDays,
                plan.seconds,
              ),
        action: labels.reset,
        onRoute: (route) {
          if (mounted && generation == _session) {
            _confirmation = route;
          } else {
            _dismissReview(route);
          }
        },
      );
      if (!approved || !current() || _failed) return;
      ++_revision;
      // Only a missing capability at review permits the original reset.
      // A stale or rejected reviewed write must never retry unconditionally.
      if (plan == null) {
        await repository.clearReadingStatistics();
      } else if (!await details!.applyReset(plan.revision)) {
        if (mounted && current()) {
          notify(context, context.l10n.readingHoursResetChanged);
          await _load();
        }
        return;
      }
      if (current()) {
        setState(() => _value = null);
        await _load();
      } else if (mounted && identical(_resetRequest, request)) {
        // A lock or navigation raced the write. Do not retain cleared totals
        // or request history under the new session.
        setState(() {
          _value = null;
          _failed = true;
        });
      }
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.insightResetFailed);
      }
    } finally {
      if (mounted && identical(_resetRequest, request)) {
        if (generation == _session) _confirmation = null;
        setState(() => _resetRequest = null);
        // Unlock may have occurred while the review or reset was settling.
        if (_value == null && !_failed) await _load();
      }
    }
  }

  Widget _buddy(ReadingStatistics value, ReadingInsights profile) {
    final journey = profile.journey;
    if (_hidden ||
        _failed ||
        _resetting ||
        journey == null ||
        !_journeyAllowed(context)) {
      return _ReadingBuddyCard(value: value, profile: profile);
    }
    return _ReadingJourney(
      key: ValueKey((_session, value.today)),
      value: value,
      profile: profile,
      journey: journey,
    );
  }

  Widget _content() {
    final data = _value;
    if (_failed && data == null) {
      return EmptyPanel(
        title: context.l10n.insightUnavailable,
        message: context.l10n.insightLoadFailed,
        action: FilledButton(onPressed: _load, child: Text(context.l10n.retry)),
      );
    }
    if (data == null) return const Center(child: LoadingSpinner());
    final wide = MediaQuery.sizeOf(context).width >= Space.rail;
    return RefreshIndicator(
      onRefresh: _load,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: Space.rail + 2 * Space.xl,
          ),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(
              horizontal: wide ? Space.xl : Space.lg,
              vertical: Space.lg,
            ),
            children: [
              if (_failed) ...[
                Semantics(
                  liveRegion: true,
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: Space.sm,
                    children: [
                      Text(context.l10n.libraryCareLastSnapshot),
                      TextButton(
                        onPressed: _load,
                        child: Text(context.l10n.retry),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: Space.lg),
              ],
              if (data.insights case final profile?) ...[
                _buddy(data, profile),
                const SizedBox(height: Space.lg),
              ],
              _Summary(value: data),
              const SizedBox(height: Space.lg),
              _Goals(value: data, onEdit: _goals),
              const SizedBox(height: Space.lg),
              if (data.days.isNotEmpty) ...[
                _Activity(
                  key: ValueKey(data.today),
                  days: data.days,
                  details:
                      _failed ||
                          ReadingScope.maybeOf(context)?.incognito == true ||
                          SecurityScope.maybeOf(context)?.sealed == true
                      ? null
                      : _details,
                ),
                const SizedBox(height: Space.lg),
              ],
              if (data.insights case final profile?) ...[
                _ReadingMixCard(profile: profile),
                const SizedBox(height: Space.lg),
              ],
              _Details(value: data),
              if (data.insights case final profile?) ...[
                const SizedBox(height: Space.lg),
                _BadgesSection(profile: profile),
                if ((profile.favoriteGenreCounts?.isNotEmpty ??
                        profile.favoriteGenres.isNotEmpty) &&
                    ReadingScope.maybeOf(context)?.incognito != true &&
                    !_failed &&
                    SecurityScope.maybeOf(context)?.sealed != true &&
                    SecurityScope.maybeOf(context)?.session.adultLocked !=
                        true) ...[
                  const SizedBox(height: Space.lg),
                  _Section(
                    title: context.l10n.statsFavoriteGenres,
                    child: SizedBox(
                      height: 48 + MediaQuery.textScalerOf(context).scale(16),
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount:
                            profile.favoriteGenreCounts?.length ??
                            profile.favoriteGenres.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(width: Space.sm),
                        itemBuilder: (context, index) {
                          final row = profile.favoriteGenreCounts?[index];
                          return Center(
                            child: row == null
                                ? Chip(
                                    avatar: const Icon(
                                      Icons.bookmark_border_rounded,
                                    ),
                                    label: Text(profile.favoriteGenres[index]),
                                  )
                                : Semantics(
                                    label: context.l10n.insightFavoriteGenre(
                                      row.genre,
                                      row.bookCount,
                                    ),
                                    excludeSemantics: true,
                                    child: Chip(
                                      label: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(row.genre),
                                          const SizedBox(width: Space.sm),
                                          CountBadge(row.bookCount),
                                        ],
                                      ),
                                    ),
                                  ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              ],
              if (widget.quotes != null) ...[
                const SizedBox(height: Space.lg),
                _Section(
                  title: context.l10n.statsMyQuotes,
                  action: TextButton.icon(
                    onPressed: _quotes,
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
                        const LoadingBar(),
                      const SizedBox(height: Space.sm),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton.tonalIcon(
                          onPressed: _newQuote,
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
    );
  }

  @override
  Widget build(BuildContext context) => _sealed
      ? const SizedBox.shrink()
      : Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                HomeToolbar(
                  context.l10n.readingHub,
                  leading: Navigator.canPop(context)
                      ? const BackButton()
                      : null,
                  actions: [
                    if (widget.quotes != null)
                      IconButton(
                        onPressed: _resetting ? null : _quotes,
                        tooltip: context.l10n.statsMyQuotes,
                        icon: const Icon(Icons.format_quote_rounded),
                      ),
                    IconButton(
                      onPressed: _resetting ? null : _load,
                      tooltip: context.l10n.refresh,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                    IconButton(
                      onPressed: _failed || _value == null || _resetting
                          ? null
                          : _reset,
                      tooltip: context.l10n.resetStatistics,
                      icon: const Icon(Icons.restart_alt_rounded),
                    ),
                  ],
                ),
                if (_resetting) const LoadingBar(),
                Expanded(
                  child: AbsorbPointer(
                    absorbing: _resetting,
                    child: _content(),
                  ),
                ),
              ],
            ),
          ),
        );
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
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Space.sm,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.titleLarge),
                ),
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
