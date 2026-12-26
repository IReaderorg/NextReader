part of 'notebook.dart';

Future<bool?> _confirmNotebookExport(
  BuildContext context, {
  required bool bookmarks,
  required String query,
  required int? index,
  required HighlightColor? color,
  required bool notesOnly,
  required bool Function() current,
}) async {
  if (!context.mounted || !current()) return null;
  bool? markdown;
  return showDialog<bool>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        final private = ReadingScope.maybeOf(context)?.incognito == true;
        final sealed = SecurityScope.maybeOf(context)?.sealed == true;
        if (private || sealed || !current()) {
          return AlertDialog(
            scrollable: true,
            content: Text(s.readingFlowExportChanged),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(s.cancel),
              ),
            ],
          );
        }
        final theme = Theme.of(context);
        final narrow = MediaQuery.sizeOf(context).width < 400;
        void finish(bool? choice) {
          if (ModalRoute.isCurrentOf(context) != true) return;
          Navigator.pop<bool>(
            context,
            choice != null && current() ? choice : null,
          );
        }

        return AlertDialog(
          scrollable: true,
          insetPadding: narrow
              ? const EdgeInsets.symmetric(
                  horizontal: Space.sm,
                  vertical: Space.lg,
                )
              : null,
          title: Text(s.readingFlowExportNotebook),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                bookmarks ? s.bookmarks : s.bookNotes,
                style: theme.textTheme.titleMedium,
              ),
              Text(
                bookmarks || index == null
                    ? s.noteWholeBook
                    : s.savedTranslationChapter(index + 1),
              ),
              if (!bookmarks && notesOnly) Text(s.noteIndexNotesOnly),
              if (!bookmarks && color != null)
                Row(
                  children: [
                    Icon(Icons.circle, size: Space.lg, color: color.color),
                    const SizedBox(width: Space.sm),
                    Flexible(child: Text(color.label(s))),
                  ],
                ),
              if (query.trim().isNotEmpty) ...[
                const SizedBox(height: Space.sm),
                Text(
                  bookmarks ? s.searchChapters : s.noteIndexQuery,
                  style: theme.textTheme.labelLarge,
                ),
                Text(query, textDirection: context.labelDirection(query)),
              ],
              const SizedBox(height: Space.md),
              Text(
                bookmarks
                    ? s.readingFlowExportBookmarksHint
                    : s.readingFlowExportNotesHint,
              ),
              const SizedBox(height: Space.sm),
              RadioGroup<bool>(
                groupValue: markdown,
                onChanged: (value) => update(() => markdown = value),
                child: Column(
                  children: [
                    for (final format in [false, true])
                      RadioListTile<bool>(
                        contentPadding: EdgeInsets.zero,
                        value: format,
                        title: Text(
                          format
                              ? s.readingFlowExportMarkdown
                              : s.readingFlowExportPlain,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => finish(null), child: Text(s.cancel)),
            FilledButton(
              onPressed: markdown == null ? null : () => finish(markdown),
              child: Text(s.readingFlowExportSave),
            ),
          ],
        );
      },
    ),
  );
}
