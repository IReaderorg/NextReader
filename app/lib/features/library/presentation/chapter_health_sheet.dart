import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/chapter_health.dart';
import '../domain/library.dart';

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
  final Future<void> Function(List<int> indices)? onRepair;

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

  Future<void> _repairAll(List<int> indices) async {
    final repair = widget.onRepair;
    if (repair == null || indices.isEmpty || _repairing) return;
    final request = _request;
    setState(() => _repairing = true);
    try {
      await repair(indices);
      if (mounted && request == _request) Navigator.pop(context);
    } catch (_) {
      if (mounted && request == _request) {
        notify(context, 'Could not queue chapter re-downloads.');
        setState(() => _repairing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final report = _report;
    final repairable = report?.repairableIndices ?? const <int>[];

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
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Chapter health',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (report != null)
                  IconButton(
                    tooltip: 'Copy report',
                    icon: const Icon(Icons.copy_rounded),
                    onPressed: () => copyText(
                      context,
                      report.formatSummary(widget.bookTitle),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: Space.sm),
            if (_failed) ...[
              const Text('Could not check downloaded chapters.'),
              const SizedBox(height: Space.md),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: Space.sm,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                  FilledButton(
                    onPressed: () {
                      if (_failed) _scan();
                    },
                    child: Text(context.l10n.retry),
                  ),
                ],
              ),
            ] else if (report == null) ...[
              LinearProgressIndicator(
                value: _total == 0 ? null : _done / _total,
              ),
              const SizedBox(height: Space.sm),
              Text(
                _total == 0
                    ? 'Checking chapters…'
                    : 'Scanned $_done of $_total downloaded chapters…',
                style: theme.textTheme.bodyMedium,
              ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () {
                    _request++;
                    Navigator.pop(context);
                  },
                  child: Text(context.l10n.cancel),
                ),
              ),
            ] else ...[
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  _StatBadge(
                    label: 'Healthy',
                    value: '${report.healthyChapters}',
                    color: colors.primaryContainer,
                    foreground: colors.onPrimaryContainer,
                  ),
                  _StatBadge(
                    label: 'Issues',
                    value: '${report.issues.length}',
                    color: report.isHealthy
                        ? colors.surfaceContainerHighest
                        : colors.errorContainer,
                    foreground: report.isHealthy
                        ? colors.onSurfaceVariant
                        : colors.onErrorContainer,
                  ),
                  if (report.missingOffline > 0)
                    _StatBadge(
                      label: 'Not downloaded',
                      value: '${report.missingOffline}',
                      color: colors.surfaceContainerHighest,
                      foreground: colors.onSurfaceVariant,
                    ),
                ],
              ),
              const SizedBox(height: Space.md),
              if (report.scannedChapters == 0)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: Space.lg),
                  child: Text(
                    'No downloaded chapters to inspect yet. Download chapters to check them for missing or broken text.',
                  ),
                )
              else if (report.isHealthy)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.lg),
                  child: Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline_rounded,
                        color: colors.primary,
                      ),
                      const SizedBox(width: Space.sm),
                      Expanded(
                        child: Text(
                          'All ${report.scannedChapters} downloaded chapters look healthy.',
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                    ],
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: report.issues.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final issue = report.issues[i];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.warning_amber_rounded,
                          color: colors.error,
                        ),
                        title: Text(
                          '#${issue.index + 1} · ${issue.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text('${issue.kind.label} — ${issue.detail}'),
                        trailing: TextButton(
                          onPressed: () {
                            Navigator.pop(context);
                            widget.onOpenChapter(issue.index);
                          },
                          child: const Text('Open'),
                        ),
                      );
                    },
                  ),
                ),
              const SizedBox(height: Space.lg),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: Space.sm,
                children: [
                  TextButton(
                    onPressed: _repairing ? null : () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                  if (repairable.isNotEmpty && widget.onRepair != null)
                    FilledButton.icon(
                      onPressed: _repairing
                          ? null
                          : () => _repairAll(repairable),
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(
                        _repairing
                            ? 'Re-downloading…'
                            : 'Re-download ${repairable.length}',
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

class _StatBadge extends StatelessWidget {
  const _StatBadge({
    required this.label,
    required this.value,
    required this.color,
    required this.foreground,
  });

  final String label;
  final String value;
  final Color color;
  final Color foreground;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: color, borderRadius: Space.pill),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Text(
        '$label: $value',
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: foreground),
      ),
    ),
  );
}
