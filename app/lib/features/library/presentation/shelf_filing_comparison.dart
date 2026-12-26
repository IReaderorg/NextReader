part of 'shelf_actions.dart';

class _FilingComparison extends StatelessWidget {
  const _FilingComparison({
    super.key,
    required this.category,
    required this.before,
    required this.now,
    required this.total,
    required this.include,
    required this.confirmed,
    required this.busy,
    required this.onConfirm,
    required this.onUndo,
  });

  final Collection category;
  final int before, total;
  final int? now;
  final bool include, confirmed, busy;
  final ValueChanged<bool> onConfirm;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final current = now;
    final satisfied = current == (include ? total : 0);
    final proposal = include
        ? s.bookFlowFilingInclude
        : s.bookFlowFilingExclude;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      category.name,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: s.undo,
                  icon: const Icon(Icons.undo_rounded),
                  onPressed: busy ? null : onUndo,
                ),
              ],
            ),
            Text(proposal, style: theme.textTheme.bodyMedium),
            const SizedBox(height: Space.xs),
            if (current == null)
              Text(
                s.bookFlowCategoryUnavailable,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              )
            else ...[
              Text(
                s.bookFlowFilingCompare(before, current, total),
                style: theme.textTheme.bodySmall,
              ),
              if (satisfied)
                Text(
                  s.bookFlowFilingAlreadySaved,
                  style: theme.textTheme.labelLarge,
                )
              else
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(s.bookFlowFilingConfirm),
                  value: confirmed,
                  onChanged: busy ? null : (value) => onConfirm(value == true),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
