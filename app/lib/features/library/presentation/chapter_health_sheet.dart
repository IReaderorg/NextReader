import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/presentation/download_messages.dart';
import '../domain/chapter_health.dart';
import '../domain/library.dart';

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

/// Modal sheet inspecting offline chapter health and offering one-tap repair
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
  int _request = 0;
  bool _failed = false;
  bool _repairing = false;
  int _done = 0;
  int _total = 0;
  ChapterHealthReport? _report;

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
      _scan();
    }
  }

  Future<void> _scan() async {
    final request = ++_request;
    bool cancelled() => !mounted || request != _request;
    setState(() {
      _report = null;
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
      if (!cancelled()) setState(() => _report = report);
    } catch (_) {
      if (!cancelled()) setState(() => _failed = true);
    }
  }

  Future<void> _repairAll(List<ChapterHealthRepair> chapters) async {
    final repair = widget.onRepair;
    if (repair == null || chapters.isEmpty || _repairing) return;
    final request = _request;
    final route = ModalRoute.of(context);
    setState(() => _repairing = true);
    try {
      await repair(chapters);
      if (!mounted || request != _request) return;
      // A dismissed sheet stays mounted until its exit animation finishes.
      if (route?.isCurrent == true) {
        Navigator.pop(context);
      } else if (route?.isActive == true) {
        setState(() => _repairing = false);
      }
    } catch (error) {
      if (!mounted || request != _request || route?.isActive != true) return;
      final strings = context.l10n;
      final issue = error is DownloadException ? error.issue : null;
      if (issue == DownloadIssue.stale) {
        notify(context, strings.healthRepairChanged);
        await _scan();
        return;
      }
      notify(context, switch (issue) {
        null => strings.healthQueueFailed,
        DownloadIssue.limit => strings.healthRepairLimit,
        final DownloadIssue reason => strings.queueIssue(reason),
      });
      setState(() => _repairing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final report = _report;
    final repairable = report?.repairs ?? const <ChapterHealthRepair>[];

    return Padding(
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
                shrinkWrap: true,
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
                                strings.healthTitle,
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                            if (report != null)
                              IconButton(
                                tooltip: strings.healthCopy,
                                icon: const Icon(Icons.copy_rounded),
                                onPressed: () => copyText(
                                  context,
                                  strings._summary(report, widget.bookTitle),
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
                      onOpenChapter: widget.onOpenChapter,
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
              const SizedBox(height: Space.lg),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: Space.sm,
                children: [
                  TextButton(
                    onPressed: _repairing ? null : () => Navigator.pop(context),
                    child: Text(strings.close),
                  ),
                  if (repairable.isNotEmpty && widget.onRepair != null)
                    FilledButton.icon(
                      onPressed: _repairing
                          ? null
                          : () => _repairAll(repairable),
                      icon: const Icon(Icons.refresh_rounded),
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
    );
  }
}

/// The heading, badges and issues share one lazy viewport. Footer actions
/// remain accessible even when large text makes the heading several lines.
class _ChapterResults extends StatelessWidget {
  const _ChapterResults({required this.report, required this.onOpenChapter});

  final ChapterHealthReport report;
  final ValueChanged<int> onOpenChapter;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SliverMainAxisGroup(
      slivers: [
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
            itemCount: report.issues.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final issue = report.issues[i];
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.warning_amber_rounded, color: colors.error),
                title: Text(
                  strings.healthChapterTitle(issue.index + 1, issue.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  strings.healthIssue(
                    strings._label(issue.kind),
                    strings._detail(issue),
                  ),
                ),
                trailing: TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    onOpenChapter(issue.index);
                  },
                  child: Text(strings.open),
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
