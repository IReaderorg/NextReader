import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../preferences/presentation/library_display.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_options.dart';

class LibraryOptionsSheet extends StatefulWidget {
  const LibraryOptionsSheet({
    super.key,
    required this.settings,
    required this.view,
  });
  final ReadingPreferences settings;
  final ShelfView view;

  @override
  State<LibraryOptionsSheet> createState() => _LibraryOptionsSheetState();
}

class _LibraryOptionsSheetState extends State<LibraryOptionsSheet> {
  late ShelfView view = widget.view;
  late ShelfLayout layout = widget.settings.layout;
  late int columns = widget.settings.columns;
  bool saving = false;

  Future<void> _apply() async {
    if (saving) return;
    setState(() => saving = true);
    final chosen = view;
    try {
      await widget.settings.update(
        shelfView: chosen.encode(),
        layout: layout,
        columns: columns,
      );
    } catch (_) {
      if (mounted) {
        setState(() => saving = false);
        notify(context, context.l10n.shelfSaveFailed);
      }
      return;
    }
    if (mounted) Navigator.pop(context, chosen);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final filters = {
      ShelfRule.unread: s.unread,
      ShelfRule.completed: s.completed,
      ShelfRule.downloaded: s.downloaded,
      ShelfRule.inProgress: s.inProgress,
      ShelfRule.finished: s.shelfFinished,
      ShelfRule.started: s.shelfStarted,
      ShelfRule.favorites: s.favorite,
    };
    final orders = {
      ShelfOrder.title: s.title,
      ShelfOrder.lastRead: s.lastRead,
      ShelfOrder.lastUpdated: s.lastUpdated,
      ShelfOrder.unread: s.unread,
      ShelfOrder.dateAdded: s.dateAdded,
      ShelfOrder.dateFetched: s.shelfDateFetched,
      ShelfOrder.total: s.totalChapters,
      ShelfOrder.source: s.source,
      ShelfOrder.author: s.author,
      ShelfOrder.progress: s.progress,
    };
    Widget toggle(ShelfDisplay flag, String label) => SwitchListTile.adaptive(
      title: Text(label),
      value: view.show(flag),
      onChanged: (_) => setState(() => view = view.toggleDisplay(flag)),
    );
    return IgnorePointer(
      ignoring: saving,
      child: BookOptions(
        filters: [
          for (final item in filters.entries)
            BookFilterTile(
              title: item.value,
              state: view.filters[item.key],
              onTap: () => setState(() => view = view.toggle(item.key)),
            ),
        ],
        sorting: [
          for (final item in orders.entries)
            ListTile(
              title: Text(item.value),
              selected: view.order == item.key,
              selectedTileColor: Theme.of(context).colorScheme.surfaceContainerLow,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              trailing: Icon(view.order == item.key
                  ? Icons.radio_button_checked
                  : Icons.radio_button_off),
              leading: view.order == item.key
                  ? Icon(view.ascending
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded)
                  : null,
              subtitle: view.order == item.key
                  ? Text(view.ascending ? s.ascending : s.descending)
                  : null,
              onTap: () => setState(() => view = view.sortBy(item.key)),
            ),
        ],
        display: [
          LibraryDisplayControls(
            layout: layout,
            columns: columns,
            onLayoutChanged: (v) => setState(() => layout = v),
            onColumnsChanged: (n) => setState(() => columns = n),
          ),
          SectionHeader(s.badge),
          toggle(ShelfDisplay.total, s.totalChapters),
          toggle(ShelfDisplay.read, s.readChapters),
          toggle(ShelfDisplay.unread, s.unreadChapters),
          toggle(ShelfDisplay.downloaded, s.downloadedChapters),
          toggle(ShelfDisplay.shortcut, s.goToLastChapter),
          toggle(ShelfDisplay.local, s.bookLocal),
          toggle(ShelfDisplay.language, s.language),
          SectionHeader(s.tabs),
          toggle(ShelfDisplay.tabs, s.showCategoryTabs),
          toggle(ShelfDisplay.all, s.showAllCategoryTab),
          toggle(ShelfDisplay.smartCategories, s.shelfAutomatic),
          toggle(ShelfDisplay.hideCategorized, s.hideCategorizedFromAll),
          toggle(ShelfDisplay.counts, s.showCountInCategoryTab),
          toggle(ShelfDisplay.resume, s.showResumeCard),
        ],
        onReset: () => setState(() {
          // User categories stay visible after Reset. Automatic tabs close.
          view = ShelfView(category: view.category > 0 ? view.category : 0);
          layout = ShelfLayout.compact;
          columns = 0;
        }),
        onApply: saving ? null : _apply,
        applyLabel: s.apply,
      ),
    );
  }
}
