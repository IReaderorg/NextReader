part of 'storage_cleanup_page.dart';

Future<bool> _confirmLibraryClear(
  BuildContext context,
  LibraryClearCounts counts,
  ValueChanged<ModalRoute<dynamic>> onRoute,
) async {
  var input = '';
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          onRoute(ModalRoute.of(context)!);
          final s = context.l10n;
          final theme = Theme.of(context);
          final colors = theme.colorScheme;
          final phrase = s.libraryClearPhrase;
          return StatefulBuilder(
            builder: (context, update) => AlertDialog(
              scrollable: true,
              icon: Icon(Icons.warning_amber_rounded, color: colors.error),
              title: Text(s.libraryClearTitle),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.libraryClearCounts(
                      counts.books,
                      counts.archived,
                      counts.chapters,
                    ),
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: Space.md),
                  Text(s.libraryClearRemove),
                  const SizedBox(height: Space.sm),
                  Text(s.libraryClearKeep),
                  const SizedBox(height: Space.md),
                  Text(s.libraryClearType(phrase)),
                  const SizedBox(height: Space.sm),
                  TextField(
                    key: const ValueKey('library-clear-confirmation'),
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: InputDecoration(labelText: s.confirm),
                    onChanged: (value) => update(() => input = value),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(s.cancel),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.error,
                    foregroundColor: colors.onError,
                  ),
                  onPressed: phrase.isNotEmpty && input == phrase
                      ? () => Navigator.pop(context, true)
                      : null,
                  child: Text(s.libraryClearTitle),
                ),
              ],
            ),
          );
        },
      ) ??
      false;
}

class _DangerZone extends StatelessWidget {
  const _DangerZone({required this.actions});
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = context.l10n;
    return Card.filled(
      margin: const EdgeInsets.only(top: Space.lg),
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(
              s.maintenanceDanger,
              icon: Icons.warning_rounded,
              color: colors.onErrorContainer,
            ),
            Text(
              s.libraryClearDanger,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onErrorContainer,
              ),
            ),
            const SizedBox(height: Space.sm),
            for (final action in actions)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.xs),
                child: SettingsGroup(children: [action]),
              ),
          ],
        ),
      ),
    );
  }
}
