part of 'personal_panel.dart';

Future<bool> _reviewRecovery(
  BuildContext context,
  PersonalRecovery preview,
  String destination,
  ValueChanged<ModalRoute<dynamic>> onRoute,
) async {
  final changes = preview.added > 0 || preview.pending > 0;
  final canApply = changes && preview.previewId.isNotEmpty;
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          onRoute(ModalRoute.of(context)!);
          final s = context.l10n;
          if (personalSyncHidden(context)) return const SizedBox.shrink();
          return AlertDialog(
            scrollable: true,
            title: Text(s.personalRecoveryPreview),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(destination, textDirection: TextDirection.ltr),
                const SizedBox(height: Space.md),
                Text(
                  s.personalRecoveryCounts(
                    preview.added,
                    preview.pending,
                    preview.duplicates,
                    preview.unavailable,
                  ),
                ),
                if (preview.titles.isNotEmpty) ...[
                  const SizedBox(height: Space.md),
                  Text(
                    s.personalRecoverySample,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final title in preview.titles.take(8))
                    Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                ],
                const SizedBox(height: Space.md),
                if (!changes)
                  Text(s.personalRecoveryEmpty)
                else if (!canApply)
                  Text(s.cloudStale)
                else ...[
                  Text(s.personalRecoveryScope),
                  if (preview.pending > 0) Text(s.personalRecoveryPendingHint),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(canApply ? s.cancel : s.done),
              ),
              if (canApply)
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(s.personalRecoveryApply),
                ),
            ],
          );
        },
      ) ??
      false;
}
