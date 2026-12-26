part of 'downloads_page.dart';

class _BatchStatus extends StatelessWidget {
  const _BatchStatus(this.owner);

  final _QueueWindow owner;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_QueueProgress?>(
    valueListenable: owner.progress,
    builder: (context, progress, _) {
      if (progress == null) return const SizedBox.shrink();
      final s = context.l10n;
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final (icon, label) = switch (progress.action) {
        _Transfer.pause => (Icons.pause_rounded, s.pause),
        _Transfer.resume => (Icons.play_arrow_rounded, s.resume),
        _Transfer.retry => (Icons.refresh_rounded, s.retry),
        _Transfer.cancel => (
          Icons.cancel_outlined,
          s.bookFlowCancelSelected(progress.total),
        ),
      };
      final fraction = progress.total > 0
          ? (progress.done / progress.total).clamp(0.0, 1.0).toDouble()
          : 0.0;
      return Material(
        color: colors.surfaceContainer,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
            Space.lg,
            Space.xs,
            Space.sm,
            Space.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(icon, semanticLabel: label, color: colors.primary),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          s.bookFlowQueueProgress(
                            progress.done,
                            progress.total,
                          ),
                          style: theme.textTheme.titleSmall,
                        ),
                        if (progress.stopping)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              progress.finished
                                  ? s.bookFlowQueueStopped
                                  : s.bookFlowQueueStopping,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (progress.finished)
                    IconButton(
                      tooltip: s.close,
                      onPressed: owner.dismissBatch,
                      icon: const Icon(Icons.close_rounded),
                    )
                  else
                    IconButton(
                      tooltip: s.bookFlowQueueStop,
                      onPressed: progress.stopping ? null : owner.stopBatch,
                      icon: const Icon(Icons.stop_circle_outlined),
                    ),
                ],
              ),
              ExcludeSemantics(
                child: LinearProgressIndicator(
                  value: fraction,
                  color: progress.issue == null ? colors.primary : colors.error,
                ),
              ),
              if (progress.issue case final issue?) ...[
                const SizedBox(height: Space.sm),
                if (progress.title case final title? when title.isNotEmpty)
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                Semantics(
                  liveRegion: progress.finished,
                  child: Text(
                    s.queueIssue(issue),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
