import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../preferences/presentation/library_display.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_options.dart';
import 'category_labels.dart';

class LibraryOptionsSheet extends StatefulWidget {
  const LibraryOptionsSheet({
    super.key,
    required this.settings,
    required this.view,
    this.categoryName,
    this.modeStyle,
  });
  final ReadingPreferences settings;
  final ShelfView view;
  final String? categoryName;
  final LibraryStyle? modeStyle;

  @override
  State<LibraryOptionsSheet> createState() => _LibraryOptionsSheetState();
}

class _LibraryOptionsSheetState extends State<LibraryOptionsSheet> {
  late ShelfView view = widget.view;
  late ShelfLayout layout = widget.settings.layout;
  late int columns = widget.settings.columns;
  late int landscapeColumns = widget.settings.landscapeColumns;
  late final String _initial;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    _initial = widget.settings.shelfView;
  }

  Future<void> _scope(bool enabled, {bool reset = false}) async {
    if (saving) return;
    final before = view;
    if (!enabled &&
        before.perCategory &&
        (widget.view.perCategory || before.hasCategoryOverride)) {
      final s = context.l10n;
      final confirmed = await confirmReaderAction(
        context,
        reset ? s.reset : s.bookFlowPerCategory,
        reset ? s.bookFlowResetViews : s.bookFlowForgetViews,
        action: reset ? s.reset : s.disable,
      );
      if (!confirmed ||
          !mounted ||
          saving ||
          !identical(view, before) ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
    }
    setState(() {
      if (reset) {
        view = ShelfView(category: view.category > 0 ? view.category : 0);
        if (widget.modeStyle?.layout == null) {
          layout = ShelfLayout.compact;
          columns = ReadingPreferences.defaultPortraitColumns;
          landscapeColumns = ReadingPreferences.defaultLandscapeColumns;
        }
      } else {
        view = view.withPerCategory(enabled);
      }
    });
  }

  Future<void> _apply() async {
    if (saving) return;
    final chosen = view;
    final encoded = chosen.encode();
    // A pending shelf query can resolve a deleted tab while this sheet is open.
    final saved = widget.settings.shelfView;
    if (saved != _initial && saved != encoded) {
      notify(context, context.l10n.bookFlowShelfChanged);
      return;
    }
    setState(() => saving = true);
    try {
      final settings = widget.settings;
      await settings.update(
        shelfView: saved == encoded ? null : encoded,
        layout: layout == settings.layout ? null : layout,
        columns: columns == settings.columns ? null : columns,
        landscapeColumns: landscapeColumns == settings.landscapeColumns
            ? null
            : landscapeColumns,
      );
    } catch (_) {
      if (mounted) {
        setState(() => saving = false);
        notify(context, context.l10n.shelfSaveFailed);
      }
      return;
    }
    if (mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, chosen);
    } else if (mounted) {
      setState(() => saving = false);
    }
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
      ShelfRule.archived: s.organizeArchived,
      ShelfRule.pinned: s.organizePinned,
    };
    final orders = libraryOrders(s);
    final name =
        SmartCategory.byId(view.category)?.label(s) ?? widget.categoryName;
    final scope = [
      SwitchListTile.adaptive(
        title: Text(s.bookFlowPerCategory),
        subtitle: Text(
          view.perCategory &&
                  view.category != 0 &&
                  name != null &&
                  name.isNotEmpty
              ? s.bookFlowCategoryScope(name)
              : s.bookFlowAllScope,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
        value: view.perCategory,
        onChanged: saving ? null : _scope,
      ),
      if (view.perCategory && view.category != 0 && view.hasCategoryOverride)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            icon: const Icon(Icons.restore_rounded),
            label: Text(s.bookFlowUseAll),
            onPressed: saving
                ? null
                : () => setState(() => view = view.resetCategory()),
          ),
        ),
    ];
    Widget toggle(ShelfDisplay flag, String label) => SwitchListTile.adaptive(
      title: Text(label),
      value: view.show(flag),
      onChanged: (_) => setState(() => view = view.toggleDisplay(flag)),
    );
    return IgnorePointer(
      ignoring: saving,
      child: BookOptions(
        filters: [
          ...scope,
          for (final item in filters.entries)
            BookFilterTile(
              title: item.value,
              state: view.filters[item.key],
              onTap: () => setState(() => view = view.toggle(item.key)),
            ),
        ],
        sorting: [
          ...scope,
          for (final item in orders.entries)
            ListTile(
              title: Text(item.value),
              selected: view.order == item.key,
              selectedTileColor: Theme.of(context)
                  .colorScheme
                  .surfaceContainerLow,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              trailing: Icon(
                view.order == item.key
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              leading: view.order == item.key
                  ? Icon(
                      view.ascending
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                    )
                  : null,
              subtitle: view.order == item.key
                  ? Text(view.ascending ? s.ascending : s.descending)
                  : null,
              onTap: () => setState(() => view = view.sortBy(item.key)),
            ),
        ],
        display: [
          if (widget.modeStyle?.layout == null) ...[
            SectionHeader(s.displayMode),
            LibraryDisplayControls(
              layout: layout,
              columns: columns,
              landscapeColumns: landscapeColumns,
              onLayoutChanged: (v) => setState(() => layout = v),
              onColumnsChanged: (n) => setState(() => columns = n),
              onLandscapeColumnsChanged: (n) =>
                  setState(() => landscapeColumns = n),
            ),
          ],
          SectionHeader(s.badge),
          ...libraryBadgeControls(s, toggle),
          SectionHeader(s.tabs),
          toggle(ShelfDisplay.tabs, s.showCategoryTabs),
          toggle(ShelfDisplay.all, s.showAllCategoryTab),
          toggle(ShelfDisplay.smartCategories, s.shelfAutomatic),
          toggle(ShelfDisplay.hideCategorized, s.hideCategorizedFromAll),
          toggle(ShelfDisplay.counts, s.showCountInCategoryTab),
          if (widget.modeStyle == null)
            toggle(ShelfDisplay.resume, s.showResumeCard),
        ],
        onReset: saving ? null : () => _scope(false, reset: true),
        onApply: saving ? null : _apply,
        applyLabel: s.apply,
      ),
    );
  }
}
