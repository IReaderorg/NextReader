import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_mutations.dart';

enum ShelfAction {
  categories,
  download,
  downloadUnread,
  read,
  unread,
  archive,
  unarchive,
  pin,
  unpin,
  remove,
}

class ShelfActionBar extends StatelessWidget {
  const ShelfActionBar({
    super.key,
    required this.onAction,
    required this.canDownload,
    this.canOrganize = false,
    this.archived = false,
  });
  final ValueChanged<ShelfAction>? onAction;
  final bool canDownload, canOrganize, archived;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    Widget action(ShelfAction item, IconData icon, String label) => IconButton(
      tooltip: label,
      icon: Icon(icon),
      onPressed: onAction == null ? null : () => onAction!(item),
    );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Wrap(
          alignment: WrapAlignment.spaceEvenly,
          children: [
            action(
              ShelfAction.categories,
              Icons.label_outline_rounded,
              s.changeCategory,
            ),
            if (canDownload) ...[
              action(ShelfAction.download, Icons.download_outlined, s.download),
              action(
                ShelfAction.downloadUnread,
                Icons.download_for_offline_outlined,
                s.downloadUnread,
              ),
            ],
            action(ShelfAction.read, Icons.done_all_rounded, s.markAsRead),
            action(
              ShelfAction.unread,
              Icons.remove_done_rounded,
              s.markAsUnread,
            ),
            if (canOrganize) ...[
              if (archived)
                action(
                  ShelfAction.unarchive,
                  Icons.unarchive_outlined,
                  s.organizeUnarchive,
                )
              else
                action(
                  ShelfAction.archive,
                  Icons.archive_outlined,
                  s.organizeArchive,
                ),
              action(ShelfAction.pin, Icons.push_pin_rounded, s.organizePin),
              action(
                ShelfAction.unpin,
                Icons.push_pin_outlined,
                s.organizeUnpin,
              ),
            ],
            action(
              ShelfAction.remove,
              Icons.remove_circle_outline_rounded,
              s.remove,
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool> confirmUnfile(BuildContext context, int count) async {
  final strings = context.l10n;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(strings.shelfUnfile),
          content: Text(strings.shelfUnfileDetails(count)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.remove),
            ),
          ],
        ),
      ) ??
      false;
}

Future<ShelfCategoryEdits?> editShelfCategories(
  BuildContext context,
  Map<Collection, int> memberships,
  Set<int> selected,
) {
  final edits = ShelfCategoryEdits(selected, {
    for (final e in memberships.entries) e.key.id: e.value,
  });
  return sheet<ShelfCategoryEdits>(
    context,
    StatefulBuilder(
      builder: (context, rebuild) {
        final s = context.l10n;
        return ListView(
          shrinkWrap: true,
          padding: Space.sheet,
          children: [
            Text(s.editCategory, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: Space.md),
            for (final group in memberships.keys)
              CheckboxListTile(
                title: MetadataLabel(group.name, maxLines: 2),
                value: edits.value(group.id),
                tristate: true,
                onChanged: (_) => rebuild(() => edits.toggle(group.id)),
              ),
            const SizedBox(height: Space.sm),
            Wrap(
              spacing: Space.sm,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(s.cancel),
                ),
                FilledButton(
                  onPressed: edits.changed
                      ? () => Navigator.pop(context, edits)
                      : null,
                  child: Text(s.apply),
                ),
              ],
            ),
          ],
        );
      },
    ),
  );
}

Future<Collection?> chooseUpdateCategory(
  BuildContext context,
  Iterable<Collection> categories,
) => sheet<Collection>(
  context,
  Builder(
    builder: (context) => ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(
          context.l10n.updateCategory,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: Space.md),
        for (final category in categories)
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: MetadataLabel(category.name, maxLines: 2),
            onTap: () => Navigator.pop(context, category),
          ),
      ],
    ),
  ),
);
