part of 'personal_panel.dart';

Future<bool> _reviewRecovery(
  BuildContext context,
  PersonalRecovery preview,
  String destination,
  String selection,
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
            insetPadding: MediaQuery.sizeOf(context).width < 360
                ? const EdgeInsets.all(Space.lg)
                : null,
            title: Text(s.personalRecoveryPreview),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  destination,
                  textDirection: destination.startsWith('https://')
                      ? TextDirection.ltr
                      : null,
                ),
                const SizedBox(height: Space.md),
                Text(
                  s.personalRecoveryCounts(
                    preview.added,
                    preview.pending,
                    preview.duplicates,
                    preview.unavailable,
                  ),
                ),
                const SizedBox(height: Space.md),
                if (!changes)
                  Text(s.personalRecoveryEmpty)
                else if (!canApply)
                  Text(s.cloudStale)
                else ...[
                  Text(s.personalRecoveryScope),
                  if (preview.pending > 0) ...[
                    const SizedBox(height: Space.sm),
                    Text(
                      s.personalRecoveryPendingHint,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ],
                ],
                const Divider(),
                Text(
                  s.personalContent,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Text(selection),
                if (preview.titles.isNotEmpty) ...[
                  const Divider(),
                  Text(
                    s.personalRecoverySample,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final title in preview.titles.take(8))
                    Padding(
                      padding: const EdgeInsets.only(top: Space.xs),
                      child: Text(title, maxLines: 3, overflow: TextOverflow.ellipsis),
                    ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  if (ModalRoute.isCurrentOf(context) == true) {
                    Navigator.pop(context, false);
                  }
                },
                child: Text(canApply ? s.cancel : s.done),
              ),
              if (canApply)
                FilledButton(
                  onPressed: () {
                    if (ModalRoute.isCurrentOf(context) == true &&
                        !personalSyncHidden(context)) {
                      Navigator.pop(context, true);
                    }
                  },
                  child: Text(s.personalRecoveryApply),
                ),
            ],
          );
        },
      ) ??
      false;
}
