import 'package:material_ui/material_ui.dart';

import '../../../design/navigation.dart';
import '../../../design/reader_tabs.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';
import 'category_labels.dart';

/// Tab taps, swipes and the category manager all select the same page.
/// Category IDs, not their visible positions, persist across a reorder.
class ShelfTabs extends StatefulWidget {
  const ShelfTabs({
    super.key,
    required this.groups,
    required this.books,
    required this.view,
    required this.selecting,
    required this.onChoose,
    required this.onManage,
    required this.page,
  });
  final Map<Collection, Set<int>> groups;
  final List<Book> books;
  final ShelfView view;
  final bool selecting;
  final ValueChanged<int> onChoose;
  final VoidCallback onManage;
  final Widget Function(List<Book>, int) page;
  @override
  State<ShelfTabs> createState() => _ShelfTabsState();
}

class _ShelfTabsState extends State<ShelfTabs> with TickerProviderStateMixin {
  late TabController _controller;
  late List<Collection> _rows;
  final _pages = <Collection, List<Book>>{};

  void _sync({bool initial = false}) {
    final view = widget.view;
    final showSmart = view.show(ShelfDisplay.smartCategories);
    _rows = [
      if (view.show(ShelfDisplay.all) || (widget.groups.isEmpty && !showSmart))
        Collection.all,
      if (showSmart) ...[
        for (final s in SmartCategory.values) Collection(s.id, ''),
      ],
      ...widget.groups.keys,
    ];
    final selected = _rows.indexWhere((c) => c.id == view.category);
    final index = selected < 0 ? 0 : selected;
    if (initial || _controller.length != _rows.length) {
      if (!initial) _controller.dispose();
      _controller = TabController(
        length: _rows.length,
        initialIndex: index,
        vsync: this,
      )..addListener(_remember);
    } else if (_controller.index != index) {
      _controller.removeListener(_remember);
      _controller.index = index;
      _controller.addListener(_remember);
    }
  }

  void _remember() {
    if (_controller.indexIsChanging || widget.selecting) return;
    final id = _rows[_controller.index].id;
    if (widget.view.category != id) widget.onChoose(id);
  }

  @override
  void initState() {
    super.initState();
    _sync(initial: true);
  }

  @override
  void didUpdateWidget(ShelfTabs old) {
    super.didUpdateWidget(old);
    if (old.groups != widget.groups ||
        old.books != widget.books ||
        old.view.show(ShelfDisplay.hideCategorized) !=
            widget.view.show(ShelfDisplay.hideCategorized) ||
        old.view.show(ShelfDisplay.smartCategories) !=
            widget.view.show(ShelfDisplay.smartCategories)) {
      _pages.clear();
    }
    if (old.groups != widget.groups || old.view != widget.view) _sync();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    // Selection changes the visible tiles without invalidating book memberships.
    List<Book> booksFor(Collection group) => _pages.putIfAbsent(group, () {
      if (SmartCategory.byId(group.id) case final smart?) {
        final categorized = smart == SmartCategory.uncategorized
            ? widget.groups.values.expand((members) => members).toSet()
            : const <int>{};
        return widget.books
            .where((b) => smart.matches(b, categorizedIds: categorized))
            .toList();
      }
      final ids = widget.groups[group];
      if (ids != null) {
        return widget.books.where((b) => ids.contains(b.id)).toList();
      }
      if (!view.show(ShelfDisplay.hideCategorized)) return widget.books;
      final categorized = widget.groups.values
          .expand((members) => members)
          .toSet();
      return widget.books.where((b) => !categorized.contains(b.id)).toList();
    });

    String name(Collection row) => row.id == 0
        ? context.l10n.all
        : SmartCategory.byId(row.id)?.label(context.l10n) ?? row.name;
    final counts = view.show(ShelfDisplay.counts);
    if (!view.show(ShelfDisplay.tabs)) {
      final row = _rows[_controller.index];
      return widget.page(booksFor(row), row.id);
    }
    final pages = [for (final row in _rows) booksFor(row)];
    return Column(
      children: [
        IgnorePointer(
          ignoring: widget.selecting,
          child: Row(
            children: [
              Expanded(
                child: ReaderTabs(
                  controller: _controller,
                  tabs: [
                    for (final (i, row) in _rows.indexed)
                      Tab(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 205),
                              child: Text(
                                name(row),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (counts) ...[
                              const SizedBox(width: 6),
                              CountBadge(pages[i].length),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: context.l10n.categories,
                onPressed: widget.onManage,
                icon: const Icon(Icons.category_outlined, size: 20),
              ),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _controller,
            physics: widget.selecting
                ? const NeverScrollableScrollPhysics()
                : null,
            children: [
              for (final (i, list) in pages.indexed)
                widget.page(list, _rows[i].id),
            ],
          ),
        ),
      ],
    );
  }
}
