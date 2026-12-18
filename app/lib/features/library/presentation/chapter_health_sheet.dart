import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../domain/chapter_health.dart';
import '../domain/library.dart';

/// Modal sheet inspecting offline chapter health and offering one-tap repair
/// for linked chapters or navigation to inspect a broken chapter.
class ChapterHealthSheet extends StatefulWidget {
  const ChapterHealthSheet({
    super.key,
    required this.bookTitle,
    required this.rows,
    required this.mapped,
    required this.readChapter,
    required this.onOpenChapter,
    this.onRepair,
  });

  final String bookTitle;
  final List<ChapterInfo> rows;
  final Set<int> mapped;
  final Future<Chapter> Function(int index) readChapter;
  final ValueChanged<int> onOpenChapter;
  final Future<void> Function(List<int> indices)? onRepair;

  @override
  State<ChapterHealthSheet> createState() => _ChapterHealthSheetState();
}

class _ChapterHealthSheetState extends State<ChapterHealthSheet> {
  bool _cancelled = false;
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
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() {
      _report = null;
      _done = 0;
      _total = widget.rows.where((r) => r.available).length;
    });
    final report = await scanBookHealth(
      rows: widget.rows,
      mapped: widget.mapped,
      read: widget.readChapter,
      cancelled: () => _cancelled,
      onProgress: (done, total) {
        if (mounted && !_cancelled) {
          setState(() {
            _done = done;
            _total = total;
          });
        }
      },
    );
    if (mounted && !_cancelled) {
      setState(() => _report = report);
    }
  }

  Future<void> _repairAll(List<int> indices) async {
    final repair = widget.onRepair;
    if (repair == null || indices.isEmpty || _repairing) return;
    setState(() => _repairing = true);
    try {
      await repair(indices);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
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
            if (report == null) ...[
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
                  if (report.repairableIndices.isNotEmpty &&
                      widget.onRepair != null)
                    FilledButton.icon(
                      onPressed: _repairing
                          ? null
                          : () => _repairAll(report.repairableIndices),
                      icon: const Icon(Icons.refresh_rounded),
                      label: Text(
                        _repairing
                            ? 'Re-downloading…'
                            : 'Re-download ${report.repairableIndices.length}',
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
