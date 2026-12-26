part of 'personal_panel.dart';

// Never offer a selection against an incomplete or ambiguous preview.
List<PersonalRecoveryBook> _recoveryChoices(PersonalRecoveryOptions options) {
  final preview = options.preview;
  final choices = options.choices;
  if (choices.length > 2000) {
    throw const PersonalFailure(PersonalIssue.limit, 'recover');
  }
  final slots = <int>{};
  var pending = 0;
  for (final book in choices) {
    if (!slots.add(book.slot)) {
      throw const PersonalFailure(PersonalIssue.changed, 'recover');
    }
    if (book.chapters == 0) pending++;
  }
  if (pending != preview.pending ||
      choices.length - pending != preview.added ||
      choices.isNotEmpty && preview.previewId.isEmpty) {
    throw const PersonalFailure(PersonalIssue.changed, 'recover');
  }
  return List<PersonalRecoveryBook>.unmodifiable(choices);
}

Future<bool> _reviewRecovery(
  BuildContext context,
  PersonalRecovery preview,
  String destination,
  String selection,
  ValueChanged<ModalRoute<dynamic>> onRoute,
) async {
  final changes = preview.added > 0 || preview.pending > 0;
  final canApply = changes && preview.previewId.isNotEmpty;
  final samples = preview.titles
      .take(8)
      .where((title) => title.trim().isNotEmpty)
      .toList(growable: false);
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          onRoute(ModalRoute.of(context)!);
          final s = context.l10n;
          if (personalSyncHidden(context)) return const SizedBox.shrink();
          final theme = Theme.of(context);
          Widget heading(String label) => Semantics(
            header: true,
            child: Text(label, style: theme.textTheme.titleSmall),
          );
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
                Material(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: Space.card,
                  child: Padding(
                    padding: const EdgeInsets.all(Space.md),
                    child: Text(
                      s.personalRecoveryCounts(
                        preview.added,
                        preview.pending,
                        preview.duplicates,
                        preview.unavailable,
                      ),
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                if (!changes)
                  Text(s.personalRecoveryEmpty)
                else if (!canApply)
                  Semantics(liveRegion: true, child: Text(s.cloudStale))
                else ...[
                  Text(s.personalRecoveryScope),
                  if (preview.pending > 0) ...[
                    const SizedBox(height: Space.sm),
                    Text(
                      s.personalRecoveryPendingHint,
                      style: theme.textTheme.titleSmall,
                    ),
                  ],
                ],
                const Divider(),
                heading(s.personalContent),
                const SizedBox(height: Space.xs),
                Text(selection),
                if (samples.isNotEmpty) ...[
                  const Divider(),
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    initiallyExpanded: true,
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    title: heading(s.personalRecoverySample),
                    subtitle: canApply && preview.added + preview.pending > 1
                        ? Text(
                            s.libraryCareRecoverySample(
                              s.formatNumber(samples.length),
                            ),
                          )
                        : null,
                    children: [
                      for (final title in samples)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: Space.xs),
                          child: MetadataLabel(title, maxLines: 5),
                        ),
                    ],
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                autofocus: true,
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
