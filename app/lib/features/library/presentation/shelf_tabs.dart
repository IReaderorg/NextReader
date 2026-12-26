import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/reader_tabs.dart';
import '../../../l10n/app_strings.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_view.dart';
import 'category_labels.dart';

/// Tab taps, swipes and the category manager all select the same page.
/// Category IDs, not their visible positions, persist across a reorder.
class ShelfTabs extends StatefulWidget {
  const ShelfTabs({
    super.key,
    required this.tabs,
    required this.view,
    required this.selecting,
    required this.onChoose,
    required this.onManage,
    required this.page,
  });
  final List<ShelfTab> tabs;
  final ShelfView view;
  final bool selecting;
  final ValueChanged<int> onChoose;
  final VoidCallback onManage;
  final Widget page;
  @override
  State<ShelfTabs> createState() => _ShelfTabsState();
}

class _ShelfTabsState extends State<ShelfTabs> with TickerProviderStateMixin {
  late TabController _controller;
  void _sync({bool initial = false}) {
    final selected = widget.tabs.indexWhere(
      (row) => row.id == widget.view.category,
    );
    final index = selected < 0 ? 0 : selected;
    if (initial || _controller.length != widget.tabs.length) {
      if (!initial) _controller.dispose();
      _controller = TabController(
        length: widget.tabs.length,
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
    final id = widget.tabs[_controller.index].id;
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
    if (old.tabs != widget.tabs ||
        old.view.category != widget.view.category ||
        old.selecting != widget.selecting) {
      _sync();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    String name(ShelfTab row) => row.id == 0
        ? context.l10n.all
        : SmartCategory.byId(row.id)?.label(context.l10n) ?? row.name;
    final counts = view.show(ShelfDisplay.counts);
    if (!view.show(ShelfDisplay.tabs)) return widget.page;
    return Column(
      children: [
        IgnorePointer(
          ignoring: widget.selecting,
          child: Row(
            children: [
              Expanded(
                child: ExcludeFocus(
                  excluding: widget.selecting,
                  child: ReaderTabs(
                  controller: _controller,
                  tabs: [
                    for (final row in widget.tabs)
                      Tab(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 205),
                              child: MetadataLabel(name(row)),
                            ),
                            if (counts) ...[
                              const SizedBox(width: 6),
                              Text(context.l10n.bookTabCount(row.count)),
                            ],
                          ],
                        ),
                      ),
                  ],
                  ),
                ),
              ),
              IconButton(
                tooltip: context.l10n.categories,
                onPressed: widget.selecting ? null : widget.onManage,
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
              for (final row in widget.tabs)
                KeyedSubtree(
                  key: ValueKey(row.id),
                  child: row.id == view.category
                      ? widget.page
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
