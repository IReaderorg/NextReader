import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/download_actions.dart';
import '../../security/security_controller.dart';
import '../domain/chapter_health.dart';
import '../domain/library.dart';
import 'chapter_actions/chapter_view.dart';

extension _HealthPresentation on AppStrings {
  String _label(ChapterIssueKind kind) => switch (kind) {
    ChapterIssueKind.empty => healthEmpty,
    ChapterIssueKind.tooShort => healthTooShort,
    ChapterIssueKind.errorPage => healthErrorPage,
    ChapterIssueKind.garbled => healthGarbled,
  };

  String _detail(ChapterHealthIssue issue) => switch (issue.reason) {
    ChapterIssueReason.empty => healthNoText,
    ChapterIssueReason.unreadable => healthUnreadable,
    ChapterIssueReason.errorPage => healthPageError,
    ChapterIssueReason.html => healthHtml,
    ChapterIssueReason.replacements => healthReplacements(
      issue.replacementCount,
    ),
    ChapterIssueReason.tooShort => healthLength(
      issue.wordCount,
      issue.characterCount,
    ),
  };

  String _summary(ChapterHealthReport report, String bookTitle) => [
    healthReportHeading(bookTitle),
    healthReportStats(
      total: report.totalChapters,
      scanned: report.scannedChapters,
      healthy: report.healthyChapters,
      issues: report.issues.length,
      missing: report.missingOffline,
    ),
    for (final issue in report.issues)
      healthReportIssue(
        issue.index + 1,
        issue.title,
        _label(issue.kind),
        _detail(issue),
      ),
  ].join('\n');
}

/// Modal sheet inspecting offline chapter health and offering confirmed repair
/// for linked chapters or navigation to inspect a broken chapter.
class ChapterHealthSheet extends StatefulWidget {
  const ChapterHealthSheet({
    super.key,
    required this.library,
    required this.bookId,
    required this.bookTitle,
    required this.onOpenChapter,
    this.onRepair,
  });

  final LibraryRepository library;
  final int bookId;
  final String bookTitle;
  final ValueChanged<int> onOpenChapter;
  final Future<void> Function(List<ChapterHealthRepair> chapters)? onRepair;

  @override
  State<ChapterHealthSheet> createState() => _ChapterHealthSheetState();
}

class _ChapterHealthSheetState extends State<ChapterHealthSheet> {
  static const _repairLimit = 10000;
  int _request = 0;
  bool _failed = false;
  bool _repairing = false;
  int _done = 0;
  int _total = 0;
  ChapterHealthReport? _report;
  final _query = TextEditingController();
  Timer? _delay;
  ChapterIssueKind? _kind;
  List<ChapterHealthIssue> _visible = const [];
  Map<int, ChapterHealthRepair> _eligible = const {};
  List<ChapterHealthRepair> _scope = const [];
  List<(int, int)> _spans = const [];
  bool _pending = false;
  Set<int>? _selected;
  int _hidden = 0;
  ({List<ChapterHealthIssue> issues, List<ChapterHealthRepair> repairs})?
  _review;
  (SecurityController?, int?, int?, bool)? _access;
  int _approval = 0;

  bool get _interactive {
    if (!mounted ||
        _repairing ||
        _pending ||
        widget.onRepair == null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final security = SecurityScope.maybeOf(context);
    return security?.busy != true &&
        security?.sealed != true &&
        _access ==
            (security, security?.coverSession, security?.artRevision, false);
  }

  void _clearSelection() {
    _approval++;
    _selected = null;
    _hidden = 0;
    _review = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    final access = (
      owner,
      owner?.coverSession,
      owner?.artRevision,
      owner?.sealed == true,
    );
    if (_access != access) {
      _access = access;
      _clearSelection();
    }
  }

  void _toggle(ChapterHealthRepair repair) {
    final selected = _selected;
    if (selected == null ||
        _review != null ||
        !_interactive ||
        _eligible[repair.index] != repair) {
      return;
    }
    if (selected.length >= _repairLimit && !selected.contains(repair.index)) {
      notify(context, context.l10n.bookFlowRepairCap(_repairLimit));
      return;
    }
    // Only visible checkboxes can change, so the hidden count stays valid.
    setState(() {
      if (!selected.add(repair.index)) selected.remove(repair.index);
    });
  }

  void _reviewSelection() {
    final selected = _selected;
    final report = _report;
    if (selected == null ||
        selected.isEmpty ||
        report == null ||
        _review != null ||
        !_interactive) {
      return;
    }
    FocusScope.of(context).unfocus();
    // Resolve the original report order once, including choices outside
    // the current filters. The review stays fixed until the user goes back.
    final issues = [
      for (final issue in report.issues)
        if (selected.contains(issue.index)) issue,
    ];
    final repairs = List<ChapterHealthRepair>.unmodifiable([
      for (final issue in issues) ?_eligible[issue.index],
    ]);
    if (repairs.length != selected.length || issues.length != repairs.length) {
      notify(context, context.l10n.healthRepairChanged);
      unawaited(_scan());
      return;
    }
    setState(() => _review = (issues: issues, repairs: repairs));
  }

  void _back() {
    if (_repairing) return;
    setState(() {
      if (_review != null) {
        _review = null;
      } else {
        _clearSelection();
      }
    });
  }

  @override
  void dispose() {
    _delay?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _filter() {
    _delay?.cancel();
    final report = _report;
    if (report == null) return;
    final search = ChapterSearch(_query.text);
    final pattern = search.pattern;
    final number = search.number;
    final matches = _kind == null && search.term.isEmpty
        ? report.issues
        : [
            for (final issue in report.issues)
              if ((_kind == null || issue.kind == _kind) &&
                  (search.term.isEmpty ||
                      issue.index + 1 == number ||
                      pattern?.hasMatch(issue.title) == true))
                issue,
          ];
    setState(() {
      _pending = false;
      _visible = matches;
      _scope = [];
      final selected = _selected;
      _hidden = selected?.length ?? 0;
      for (final issue in matches) {
        final repair = _eligible[issue.index];
        if (repair == null) continue;
        _scope.add(repair);
        if (selected?.contains(issue.index) == true) _hidden--;
      }
      _spans = _ranges(_scope);
    });
  }

  void _search(String value) {
    _delay?.cancel();
    if (!ChapterSearch.defer(_report?.issues.length ?? 0, value)) {
      _filter();
      return;
    }
    if (!_pending) setState(() => _pending = true);
    _delay = Timer(ChapterSearch.delay, _filter);
  }

  // Only join consecutive, eligible ordinals. Never imply that a gap or
  // an unavailable chapter between two affected rows will be replaced.
  List<(int, int)> _ranges(List<ChapterHealthRepair> chapters) {
    final spans = <(int, int)>[];
    var i = 0;
    while (i < chapters.length && spans.length < 8) {
      final start = chapters[i++].index + 1;
      var end = start;
      while (i < chapters.length && chapters[i].index == end) {
        end++;
        i++;
      }
      spans.add((start, end));
    }
    if (i < chapters.length) spans.add((0, 0));
    return spans;
  }

  String _rangeLabel(AppStrings s, List<(int, int)> spans) => [
    for (final (start, end) in spans)
      if (start == 0)
        '…'
      else if (start == end)
        '#${s.formatNumber(start)}'
      else
        '#${s.formatNumber(start)}–${s.formatNumber(end)}',
  ].join(' · ');

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void didUpdateWidget(ChapterHealthSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId != widget.bookId ||
        !identical(oldWidget.library, widget.library)) {
      _query.clear();
      _kind = null;
      _scan();
    } else if (oldWidget.onRepair != widget.onRepair) {
      _clearSelection();
    }
  }

  Future<void> _scan() async {
    _delay?.cancel();
    final request = ++_request;
    bool cancelled() => !mounted || request != _request;
    setState(() {
      _clearSelection();
      _report = null;
      _pending = false;
      _scope = const [];
      _visible = const [];
      _eligible = const {};
      _failed = false;
      _repairing = false;
      _done = _total = 0;
    });
    try {
      final report = await widget.library.scanChapterHealth(
        widget.bookId,
        cancelled: cancelled,
        onProgress: (done, total) {
          if (cancelled() || _report != null || _failed) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
      );
      if (cancelled()) return;
      _report = report;
      _eligible = {for (final item in report.repairs) item.index: item};
      _filter();
    } catch (_) {
      if (!cancelled()) setState(() => _failed = true);
    }
  }

  Future<void> _repair(List<ChapterHealthRepair> chapters) async {
    if (!_interactive || chapters.isEmpty || _report == null) return;
    final repair = widget.onRepair;
    final review = _review;
    if (repair == null ||
        _selected != null && !identical(review?.repairs, chapters)) {
      return;
    }
    if (chapters.length > _repairLimit) {
      notify(context, context.l10n.bookFlowRepairCap(_repairLimit));
      return;
    }
    if (chapters.any((item) => _eligible[item.index] != item)) return;
    final request = _request;
    final approval = _approval;
    final scope = _scope;
    final route = ModalRoute.of(context);
    bool current() =>
        _interactive &&
        request == _request &&
        approval == _approval &&
        identical(scope, _scope) &&
        identical(review?.repairs, _review?.repairs) &&
        repair == widget.onRepair;
    final single = chapters.length == 1
        ? (review?.issues ?? _visible).firstWhere(
            (issue) => issue.index == chapters.single.index,
          )
        : null;
    final spans = identical(chapters, _scope) ? _spans : _ranges(chapters);
    DownloadIssue? failure;
    var retry = false;
    while (current()) {
      if (!mounted) return;
      final strings = context.l10n;
      final confirmed = await confirmReaderAction(
        context,
        single == null
            ? strings.healthRepair(chapters.length)
            : strings.healthChapterTitle(single.index + 1, single.title),
        [
          if (retry)
            switch (failure) {
              null => strings.healthQueueFailed,
              DownloadIssue.limit => strings.healthRepairLimit,
              final DownloadIssue reason => strings.queueIssue(reason),
            },
          if (single == null) _rangeLabel(strings, spans),
          strings.bookFlowRepairWarning,
        ].join('\n\n'),
        action: retry ? strings.retry : strings.healthRepair(chapters.length),
      );
      if (!confirmed || !current()) return;
      setState(() => _repairing = true);
      try {
        await repair(chapters);
        if (!mounted || request != _request) return;
        if (approval != _approval) {
          setState(() => _repairing = false);
          return;
        }
        // A dismissed sheet stays mounted until its exit animation finishes.
        if (route?.isCurrent == true) {
          Navigator.pop(context);
        } else if (route?.isActive == true) {
          setState(() => _repairing = false);
        }
        return;
      } catch (error) {
        if (!mounted || request != _request || route?.isActive != true) return;
        if (approval != _approval) {
          setState(() => _repairing = false);
          return;
        }
        failure = error is DownloadException ? error.issue : null;
        if (failure == DownloadIssue.stale) {
          notify(context, context.l10n.healthRepairChanged);
          await _scan();
          return;
        }
        setState(() => _repairing = false);
        retry = true;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final report = _report;
    final selected = _selected;
    final review = _review;
    final scope = _scope;
    bool sameScope() =>
        mounted &&
        identical(scope, _scope) &&
        identical(selected, _selected) &&
        identical(review?.repairs, _review?.repairs);
    final repairable = widget.onRepair == null
        ? const <ChapterHealthRepair>[]
        : review?.repairs ?? _scope;
    final canChoose = _interactive;

    return PopScope<void>(
      // Dismissing a confirmed repair leaves the queued work with its owner.
      // A selection still handles Back locally to preserve its review.
      canPop: selected == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && selected != null) _back();
      },
      child: Padding(
        padding: Space.sheet,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.78,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: CustomScrollView(
                  key: review == null
                      ? PageStorageKey(_request)
                      : ValueKey(review.issues),
                  shrinkWrap:
                      (review?.issues.length ?? report?.issues.length ?? 0) <
                      20,
                  primary: false,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  review == null
                                      ? strings.healthTitle
                                      : strings.bookFlowReviewRepairs(
                                          review.issues.length,
                                        ),
                                  style: theme.textTheme.titleLarge,
                                ),
                              ),
                              if (report != null && review == null)
                                IconButton(
                                  tooltip: strings.healthCheck,
                                  icon: const Icon(Icons.refresh_rounded),
                                  onPressed: _repairing ? null : _scan,
                                ),
                              if (report != null && review == null)
                                IconButton(
                                  tooltip: strings.healthCopy,
                                  icon: const Icon(Icons.copy_rounded),
                                  onPressed: _repairing
                                      ? null
                                      : () => copyText(
                                          context,
                                          strings._summary(
                                            report,
                                            widget.bookTitle,
                                          ),
                                        ),
                                ),
                            ],
                          ),
                          const SizedBox(height: Space.sm),
                          if (_failed)
                            Text(strings.healthScanFailed)
                          else if (report == null) ...[
                            LinearProgressIndicator(
                              value: _total == 0 ? null : _done / _total,
                            ),
                            const SizedBox(height: Space.sm),
                            Text(
                              _total == 0
                                  ? strings.healthChecking
                                  : strings.healthProgress(_done, _total),
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (report != null)
                      _ChapterResults(
                        report: report,
                        visible: review?.issues ?? _visible,
                        filters: review == null
                            ? _filters(context, report, repairable)
                            : const SizedBox.shrink(),
                        reviewing: review != null,
                        selected: selected,
                        onToggle: !canChoose || review != null
                            ? null
                            : (repair) {
                                if (sameScope()) _toggle(repair);
                              },
                        onOpenChapter:
                            _repairing || _pending || selected != null
                            ? null
                            : widget.onOpenChapter,
                        repairs: selected != null || repairable.length > 1
                            ? _eligible
                            : const {},
                        onRepair: !canChoose || selected != null
                            ? null
                            : (chapters) {
                                if (sameScope()) unawaited(_repair(chapters));
                              },
                      ),
                  ],
                ),
              ),
              if (_failed) ...[
                const SizedBox(height: Space.md),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: Space.sm,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(strings.close),
                    ),
                    FilledButton(
                      onPressed: () {
                        if (_failed) _scan();
                      },
                      child: Text(strings.retry),
                    ),
                  ],
                ),
              ] else if (report == null) ...[
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: () {
                      _request++;
                      Navigator.pop(context);
                    },
                    child: Text(strings.cancel),
                  ),
                ),
              ] else ...[
                const SizedBox(height: Space.sm),
                if (selected != null &&
                    review == null &&
                    !_pending &&
                    _hidden > 0)
                  Semantics(
                    liveRegion: true,
                    child: Text(strings.bookFlowHiddenRepairs(_hidden)),
                  ),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: Space.sm,
                  children: [
                    if (selected == null) ...[
                      TextButton(
                        onPressed: _repairing
                            ? null
                            : () => Navigator.pop(context),
                        child: Text(strings.close),
                      ),
                      if (widget.onRepair != null &&
                          _eligible.length > 1 &&
                          repairable.isNotEmpty)
                        IconButton(
                          tooltip: strings.selectChapters,
                          icon: const Icon(Icons.checklist_rounded),
                          onPressed: !canChoose
                              ? null
                              : () {
                                  if (_interactive &&
                                      _selected == null &&
                                      identical(report, _report)) {
                                    setState(() => _selected = <int>{});
                                  }
                                },
                        ),
                    ] else if (review == null) ...[
                      IconButton(
                        tooltip: strings.catalogCancelSelection,
                        icon: const Icon(Icons.close),
                        onPressed: _back,
                      ),
                      FilledButton(
                        onPressed: canChoose && selected.isNotEmpty
                            ? () {
                                if (sameScope()) _reviewSelection();
                              }
                            : null,
                        child: Text(
                          strings.bookFlowReviewRepairs(selected.length),
                        ),
                      ),
                    ] else
                      TextButton(
                        onPressed: _repairing ? null : _back,
                        child: Text(strings.back),
                      ),
                    if ((selected == null || review != null) &&
                        repairable.isNotEmpty)
                      FilledButton.icon(
                        onPressed: !canChoose
                            ? null
                            : () {
                                if (sameScope()) unawaited(_repair(repairable));
                              },
                        icon: const Icon(Icons.download_outlined),
                        label: Text(
                          _repairing
                              ? strings.healthRepairing
                              : strings.healthRepair(repairable.length),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _filters(
    BuildContext context,
    ChapterHealthReport report,
    List<ChapterHealthRepair> repairable,
  ) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (report.missingOffline > 0) ...[
          Text(s.bookFlowHealthMissing),
          const SizedBox(height: Space.md),
        ],
        if (report.issues.isNotEmpty) ...[
          TextField(
            controller: _query,
            enabled: !_repairing,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: _search,
            onSubmitted: (_) => _filter(),
            decoration: InputDecoration(
              labelText: s.bookFlowHealthSearch,
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _query,
                builder: (_, input, _) => input.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: s.clearSearch,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: _repairing
                            ? null
                            : () {
                                _query.clear();
                                _filter();
                              },
                      ),
              ),
            ),
          ),
          if (report.issues.length > 1 || _kind != null)
            Wrap(
              spacing: Space.sm,
              children: [
                for (final kind in ChapterIssueKind.values)
                  ChoiceChip(
                    label: Text(s._label(kind)),
                    selected: _kind == kind,
                    onSelected: _repairing
                        ? null
                        : (selected) {
                            _kind = selected ? kind : null;
                            _filter();
                          },
                  ),
              ],
            ),
          Semantics(
            liveRegion: true,
            child: Text(
              _pending
                  ? s.loading
                  : _visible.isEmpty
                  ? s.noMatchesFound
                  : s.bookFlowHealthScope(_visible.length, repairable.length),
            ),
          ),
          if (!_pending && repairable.isNotEmpty)
            Text(_rangeLabel(s, _spans), textDirection: TextDirection.ltr),
          const SizedBox(height: Space.sm),
        ],
      ],
    );
  }
}

/// The heading, badges and issues share one lazy viewport. Footer actions
/// remain accessible even when large text makes the heading several lines.
class _ChapterResults extends StatelessWidget {
  const _ChapterResults({
    required this.report,
    required this.visible,
    required this.filters,
    required this.reviewing,
    required this.selected,
    required this.onToggle,
    required this.onOpenChapter,
    required this.repairs,
    required this.onRepair,
  });

  final ChapterHealthReport report;
  final List<ChapterHealthIssue> visible;
  final Widget filters;
  final bool reviewing;
  final Set<int>? selected;
  final ValueChanged<ChapterHealthRepair>? onToggle;
  final ValueChanged<int>? onOpenChapter;
  final Map<int, ChapterHealthRepair> repairs;
  final ValueChanged<List<ChapterHealthRepair>>? onRepair;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SliverMainAxisGroup(
      slivers: [
        if (!reviewing)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: Space.md),
              child: Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  _StatBadge(
                    label: strings.healthHealthy(report.healthyChapters),
                    color: colors.primaryContainer,
                    foreground: colors.onPrimaryContainer,
                  ),
                  _StatBadge(
                    label: strings.healthIssues(report.issues.length),
                    color: report.isHealthy
                        ? colors.surfaceContainerHighest
                        : colors.errorContainer,
                    foreground: report.isHealthy
                        ? colors.onSurfaceVariant
                        : colors.onErrorContainer,
                  ),
                  if (report.missingOffline > 0)
                    _StatBadge(
                      label: strings.healthMissing(report.missingOffline),
                      color: colors.surfaceContainerHighest,
                      foreground: colors.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
        SliverToBoxAdapter(child: filters),
        if (report.scannedChapters == 0 || report.isHealthy)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.lg),
              child: report.scannedChapters == 0
                  ? Text(strings.healthNone)
                  : Row(
                      children: [
                        Icon(
                          Icons.check_circle_outline_rounded,
                          color: colors.primary,
                        ),
                        const SizedBox(width: Space.sm),
                        Expanded(
                          child: Text(
                            strings.healthAllGood(report.scannedChapters),
                            style: theme.textTheme.bodyLarge,
                          ),
                        ),
                      ],
                    ),
            ),
          )
        else
          SliverList.separated(
            itemCount: visible.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final issue = visible[i];
              final repair = repairs[issue.index];
              final title = strings.healthChapterTitle(
                issue.index + 1,
                issue.title,
              );
              final detail = strings.healthIssue(
                strings._label(issue.kind),
                strings._detail(issue),
              );
              if (selected != null && !reviewing && repair != null) {
                return CheckboxListTile(
                  key: ValueKey(issue.index),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(detail),
                  value: selected!.contains(issue.index),
                  onChanged: onToggle == null ? null : (_) => onToggle!(repair),
                );
              }
              return ListTile(
                key: ValueKey(issue.index),
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.warning_amber_rounded, color: colors.error),
                title: Text(
                  title,
                  maxLines: reviewing ? null : 2,
                  overflow: reviewing
                      ? TextOverflow.visible
                      : TextOverflow.ellipsis,
                ),
                subtitle: selected != null
                    ? Text(detail)
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(detail),
                          Wrap(
                            spacing: Space.sm,
                            children: [
                              TextButton(
                                onPressed: onOpenChapter == null
                                    ? null
                                    : () {
                                        if (ModalRoute.isCurrentOf(context) !=
                                            true) {
                                          return;
                                        }
                                        Navigator.pop(context);
                                        onOpenChapter!(issue.index);
                                      },
                                child: Text(strings.open),
                              ),
                              if (repair != null)
                                TextButton.icon(
                                  onPressed: onRepair == null
                                      ? null
                                      : () => onRepair!([repair]),
                                  icon: const Icon(Icons.download_outlined),
                                  label: Text(strings.healthRepair(1)),
                                ),
                            ],
                          ),
                        ],
                      ),
              );
            },
          ),
      ],
    );
  }
}

class _StatBadge extends StatelessWidget {
  const _StatBadge({
    required this.label,
    required this.color,
    required this.foreground,
  });

  final String label;
  final Color color;
  final Color foreground;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: color, borderRadius: Space.pill),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: foreground),
      ),
    ),
  );
}
