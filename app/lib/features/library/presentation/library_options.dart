import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../preferences/presentation/library_display.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_options.dart';

typedef LibraryOptions = ({ShelfFilter filter, Order order});

/// Older callers pass a single filter and order. The shelf uses a ShelfView
/// so it can combine filters and preserve independent display choices.
class LibraryOptionsSheet extends StatefulWidget {
  const LibraryOptionsSheet({
    super.key,
    required this.settings,
    this.options,
    this.view,
  }) : assert((options == null) != (view == null));
  final ReadingPreferences settings;
  final LibraryOptions? options;
  final ShelfView? view;
  @override
  State<LibraryOptionsSheet> createState() => _LibraryOptionsSheetState();
}

const _filters = {
  ShelfFilter.unread: ShelfRule.unread,
  ShelfFilter.reading: ShelfRule.inProgress,
  ShelfFilter.finished: ShelfRule.finished,
  ShelfFilter.favorites: ShelfRule.favorites,
};
const _orders = {
  Order.recent: ShelfOrder.lastRead,
  Order.title: ShelfOrder.title,
  Order.author: ShelfOrder.author,
  Order.progress: ShelfOrder.progress,
};

ShelfView _fromLegacy(LibraryOptions options) {
  final filter = _filters[options.filter];
  return ShelfView(
    filters: {?filter: true},
    order: _orders[options.order]!,
    ascending: options.order != Order.recent && options.order != Order.progress,
  );
}

class _LibraryOptionsSheetState extends State<LibraryOptionsSheet> {
  late ShelfView view = widget.view ?? _fromLegacy(widget.options!);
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
        notify(context, 'Could not save your library settings. Try again.');
      }
      return;
    }
    if (!mounted) return;
    if (widget.view != null) {
      Navigator.pop(context, chosen);
    } else {
      final filter = _filters.keys
          .where((k) => chosen.filters[_filters[k]] == true)
          .firstOrNull;
      final order = _orders.keys
          .where((k) => _orders[k] == chosen.order)
          .firstOrNull;
      Navigator.pop(context, (
        filter: filter ?? ShelfFilter.all,
        order: order ?? Order.title,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final filters = {
      ShelfRule.unread: s.unread,
      ShelfRule.finished: 'Finished reading',
      ShelfRule.downloaded: s.downloaded,
      ShelfRule.inProgress: s.inProgress,
      ShelfRule.started: 'Started reading',
      ShelfRule.favorites: s.favorite,
    };
    final orders = {
      ShelfOrder.title: s.title,
      ShelfOrder.lastRead: s.lastRead,
      ShelfOrder.dateAdded: s.dateAdded,
      ShelfOrder.unread: s.unread,
      ShelfOrder.total: s.totalChapters,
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
              leading: Icon(
                view.order != item.key
                    ? Icons.sort_rounded
                    : view.ascending
                    ? Icons.arrow_upward_rounded
                    : Icons.arrow_downward_rounded,
              ),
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
          toggle(ShelfDisplay.read, s.readChapters),
          toggle(ShelfDisplay.unread, s.unreadChapters),
          toggle(ShelfDisplay.downloaded, s.downloadedChapters),
          toggle(ShelfDisplay.shortcut, s.goToLastChapter),
          SectionHeader(s.tabs),
          toggle(ShelfDisplay.tabs, s.showCategoryTabs),
          toggle(ShelfDisplay.all, s.showAllCategoryTab),
          toggle(ShelfDisplay.smartCategories, 'Show automatic categories'),
          toggle(ShelfDisplay.hideCategorized, s.hideCategorizedFromAll),
          toggle(ShelfDisplay.counts, s.showCountInCategoryTab),
          toggle(ShelfDisplay.resume, s.showResumeCard),
        ],
        onReset: () => setState(() {
          view = ShelfView();
          layout = ShelfLayout.compact;
          columns = 0;
        }),
        onApply: saving ? null : _apply,
        applyLabel: s.apply,
      ),
    );
  }
}
