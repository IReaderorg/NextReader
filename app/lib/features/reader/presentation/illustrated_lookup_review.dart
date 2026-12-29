part of 'source_illustrated_action.dart';

Iterable<Widget> _illustratedOrigins(ThemeData theme, List<String> origins) =>
    origins.map(
      (origin) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Text(
          origin,
          textDirection: TextDirection.ltr,
          style: theme.textTheme.titleSmall,
        ),
      ),
    );

/// List approval and image approval are intentionally independent. The
/// provider may use different approved origins for these two operations.
class _IllustratedLookupReview extends StatelessWidget {
  const _IllustratedLookupReview({
    required this.selection,
    this.selected = false,
    required this.issue,
    required this.approve,
    required this.cancel,
  });

  final _IllustratedBook selection;
  final bool selected;
  final SourceIssue? issue;
  final VoidCallback approve;
  final VoidCallback cancel;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Space.rail),
        child: ListView(
          padding: const EdgeInsets.all(Space.page),
          children: [
            MetadataLabel(
              selection.book.title,
              maxLines: 3,
              style: theme.textTheme.titleLarge,
            ),
            MetadataLabel(
              selection.source.name,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: Space.xl),
            Text(
              selected ? s.imageReaderRequestPages : s.imageReaderLookupTitle,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: Space.sm),
            Text(selected ? s.imageReaderRequestHint : s.imageReaderLookupHint),
            const SizedBox(height: Space.md),
            ..._illustratedOrigins(theme, selection.index.origins),
            if (issue case final problem?) ...[
              const SizedBox(height: Space.lg),
              Semantics(
                liveRegion: true,
                child: Text(
                  problem == SourceIssue.staleModule ||
                          problem == SourceIssue.expired
                      ? s.imageReaderLookupExpired
                      : problem.label(s),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: problem == SourceIssue.cancelled
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.error,
                  ),
                ),
              ),
            ],
            const SizedBox(height: Space.xl),
            FilledButton(
              onPressed: approve,
              child: Text(
                issue != null
                    ? s.imageReaderLookupRetry
                    : selected
                    ? s.approve
                    : s.imageReaderLoadChapters,
              ),
            ),
            TextButton(onPressed: cancel, child: Text(s.cancel)),
          ],
        ),
      ),
    );
  }
}

class _IllustratedLookupProgress extends StatelessWidget {
  const _IllustratedLookupProgress({
    required this.label,
    required this.onCancel,
  });

  final String label;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(Space.page),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const LoadingSpinner.page(),
          const SizedBox(height: Space.lg),
          Semantics(
            liveRegion: true,
            child: Text(label, textAlign: TextAlign.center),
          ),
          const SizedBox(height: Space.md),
          OutlinedButton(onPressed: onCancel, child: Text(context.l10n.cancel)),
        ],
      ),
    ),
  );
}
