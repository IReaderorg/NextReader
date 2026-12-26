part of 'opds_catalog.dart';

class _OpdsReview extends StatelessWidget {
  const _OpdsReview({required this.entry});

  final OpdsEntry entry;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final type = theme.textTheme;
    final colors = theme.colorScheme;
    final route = ModalRoute.of(context);

    void finish(bool approved) {
      if (route?.isCurrent == true) Navigator.pop(context, approved);
    }

    // Keep the format isolated inside the translated question. Catalog
    // metadata and the actual download host each have their own paragraph.
    final format = '\u2066${entry.format.toUpperCase()}\u2069';
    return AlertDialog(
      scrollable: true,
      insetPadding: MediaQuery.sizeOf(context).width < 360
          ? const EdgeInsets.all(Space.lg)
          : null,
      title: Text(entry.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (entry.author.trim().isNotEmpty) ...[
            Text(
              entry.author,
              style: type.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
            const SizedBox(height: Space.lg),
          ],
          SelectableText(s.opdsConfirm(format), style: type.bodyLarge),
          const SizedBox(height: Space.sm),
          Material(
            color: colors.surfaceContainerHighest,
            borderRadius: Space.control,
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: SelectableText(
                entry.host,
                textDirection: TextDirection.ltr,
                style: type.titleMedium?.copyWith(color: colors.onSurface),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => finish(false), child: Text(s.cancel)),
        FilledButton(onPressed: () => finish(true), child: Text(s.download)),
      ],
    );
  }
}
