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
          scrollable: true,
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
  final groups = memberships.keys.toList(growable: false);
  var dismissed = false;
  return sheet<ShelfCategoryEdits>(
    context,
    StatefulBuilder(
      builder: (context, rebuild) {
        final s = context.l10n;
        void finish(ShelfCategoryEdits? result) {
          if (dismissed || ModalRoute.of(context)?.isCurrent != true) return;
          dismissed = true;
          Navigator.pop(context, result);
        }

        final actions = Wrap(
          spacing: Space.sm,
          alignment: WrapAlignment.end,
          children: [
            TextButton(onPressed: () => finish(null), child: Text(s.cancel)),
            FilledButton(
              onPressed: edits.changed ? () => finish(edits) : null,
              child: Text(s.apply),
            ),
          ],
        );
        return Padding(
          padding: Space.sheet,
          child: LayoutBuilder(
            builder: (context, box) {
              final pinActions = box.maxHeight >=
                  MediaQuery.textScalerOf(context).scale(16) * 12;
              final list = ListView.builder(
                shrinkWrap: true,
                itemCount: groups.length + (pinActions ? 1 : 2),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return ListTile(
                      title: Text(
                        s.editCategory,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      subtitle: Text(
                        MaterialLocalizations.of(context)
                            .selectedRowCountTitle(selected.length),
                      ),
                    );
                  }
                  if (index > groups.length) return actions;
                  final group = groups[index - 1];
                  return CheckboxListTile(
                    key: ValueKey(group.id),
                    title: MetadataLabel(group.name, maxLines: 2),
                    value: edits.value(group.id),
                    tristate: true,
                    onChanged: (_) {
                      if (!dismissed) rebuild(() => edits.toggle(group.id));
                    },
                  );
                },
              );
              if (!pinActions) return list;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(child: list),
                  const Divider(),
                  actions,
                ],
              );
            },
          ),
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
