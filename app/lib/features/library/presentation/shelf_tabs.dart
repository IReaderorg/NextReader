import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/reader_tabs.dart';
import '../../../design/theme.dart';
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
  static const _eagerLimit = 24;
  TabController? _controller;
  int _index = -1;

  void _sync() {
    final tabs = widget.tabs;
    final id = widget.view.category;
    if (_index < 0 || _index >= tabs.length || tabs[_index].id != id) {
      _index = tabs.indexWhere((row) => row.id == id);
    }
    final controller = _controller;
    if (_index < 0 || tabs.length > _eagerLimit) {
      controller?.dispose();
      _controller = null;
    } else if (controller == null || controller.length != tabs.length) {
      controller?.dispose();
      _controller = TabController(
        length: tabs.length,
        initialIndex: _index,
        vsync: this,
      )..addListener(_remember);
    } else if (controller.index != _index) {
      controller.removeListener(_remember);
      controller.index = _index;
      controller.addListener(_remember);
    }
  }

  void _remember() {
    final controller = _controller;
    if (controller == null || controller.indexIsChanging || widget.selecting) {
      return;
    }
    final id = widget.tabs[controller.index].id;
    if (widget.view.category != id) widget.onChoose(id);
  }

  void _choose(int index) {
    if (!mounted ||
        widget.selecting ||
        index < 0 ||
        index >= widget.tabs.length ||
        index == _index ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    widget.onChoose(widget.tabs[index].id);
  }

  @override
  void initState() {
    super.initState();
    _sync();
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
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    String name(ShelfTab row) => row.id == 0
        ? context.l10n.all
        : SmartCategory.byId(row.id)?.label(context.l10n) ?? row.name;
    final counts = view.show(ShelfDisplay.counts);
    if (!view.show(ShelfDisplay.tabs) || _index < 0) return widget.page;
    final controller = _controller;
    return Column(
      children: [
        IgnorePointer(
          ignoring: widget.selecting,
          child: Row(
            children: [
              Expanded(
                child: ExcludeFocus(
                  excluding: widget.selecting,
                  child: controller == null
                      ? _longStrip(context, name, counts)
                      : ReaderTabs(
                          controller: controller,
                          tabs: [
                            for (final row in widget.tabs)
                              Tab(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 205,
                                      ),
                                      child: MetadataLabel(name(row)),
                                    ),
                                    if (counts) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        context.l10n.bookTabCount(row.count),
                                      ),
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
          child: controller == null
              ? _CategorySwipe(
                  key: ValueKey((view.category, _index)),
                  index: _index,
                  shelf: widget,
                  onChoose: _choose,
                )
              : TabBarView(
                  controller: controller,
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

  Widget _longStrip(
    BuildContext context,
    String Function(ShelfTab) name,
    bool counts,
  ) {
    final style =
        Theme.of(context).textTheme.labelLarge ??
        DefaultTextStyle.of(context).style;
    final font = MediaQuery.textScalerOf(context).scale(style.fontSize ?? 14);
    return LayoutBuilder(
      builder: (context, box) {
        // A known stride lets us start at any category without laying out
        // intervening names. Only the visible items need localized labels.
        final extent = math.min(
          box.maxWidth,
          font * (counts ? 10 : 8) + 2 * Space.md,
        );
        return SizedBox(
          height: math.max(
            Space.target,
            font * (style.height ?? 1.5) + 2 * Space.sm + 3,
          ),
          child: _CategoryStrip(
            key: ValueKey((extent, box.maxWidth, Directionality.of(context))),
            extent: extent,
            width: box.maxWidth,
            index: _index,
            tabs: widget.tabs,
            name: name,
            counts: counts,
            onChoose: _choose,
          ),
        );
      },
    );
  }
}

class _CategoryStrip extends StatefulWidget {
  const _CategoryStrip({
    super.key,
    required this.extent,
    required this.width,
    required this.index,
    required this.tabs,
    required this.name,
    required this.counts,
    required this.onChoose,
  });

  final double extent, width;
  final int index;
  final List<ShelfTab> tabs;
  final String Function(ShelfTab) name;
  final bool counts;
  final ValueChanged<int> onChoose;

  @override
  State<_CategoryStrip> createState() => _CategoryStripState();
}

class _CategoryStripState extends State<_CategoryStrip> {
  double get _target => ((widget.index + .5) * widget.extent - widget.width / 2)
      .clamp(
        0.0,
        math.max(0.0, widget.tabs.length * widget.extent - widget.width),
      )
      .toDouble();
  late final _scroll = ScrollController(
    initialScrollOffset: _target,
    keepScrollOffset: false,
  );
  bool _active = false;
  bool _focused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (visible && !_active) _reveal();
    _active = visible;
  }

  @override
  void didUpdateWidget(_CategoryStrip old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index ||
        old.tabs.length != widget.tabs.length ||
        old.tabs[old.index].id != widget.tabs[widget.index].id) {
      _reveal();
    }
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_active || !_scroll.hasClients) return;
      final position = _scroll.position;
      final start = widget.index * widget.extent;
      if (start >= position.pixels &&
          start + widget.extent <=
              position.pixels + position.viewportDimension &&
          !position.isScrollingNotifier.value) {
        return;
      }
      final offset = _target;
      if (activeMotion(context) &&
          (position.pixels - offset).abs() <= widget.width) {
        _scroll.animateTo(
          offset,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      } else {
        _scroll.jumpTo(offset);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final forward = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            widget.onChoose(widget.index + forward),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            widget.onChoose(widget.index - forward),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            widget.onChoose(0),
        const SingleActivator(LogicalKeyboardKey.end): () =>
            widget.onChoose(widget.tabs.length - 1),
        const SingleActivator(LogicalKeyboardKey.enter): _reveal,
        const SingleActivator(LogicalKeyboardKey.space): _reveal,
      },
      child: Focus(
        onFocusChange: (focused) {
          if (!mounted) return;
          setState(() => _focused = focused);
          if (focused) _reveal();
        },
        child: ListView.builder(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          itemExtent: widget.extent,
          itemCount: widget.tabs.length,
          addAutomaticKeepAlives: false,
          itemBuilder: _tab,
        ),
      ),
    );
  }

  Widget _tab(BuildContext context, int index) {
    final row = widget.tabs[index];
    final selected = widget.index == index;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style =
        (theme.textTheme.labelLarge ?? DefaultTextStyle.of(context).style)
            .copyWith(
              color: selected ? colors.primary : colors.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : null,
            );
    final name = widget.name(row);
    final count = widget.counts ? context.l10n.bookTabCount(row.count) : null;
    final position = MaterialLocalizations.of(context)
        .tabLabel(tabIndex: index + 1, tabCount: widget.tabs.length);
    void choose() {
      if (mounted &&
          index < widget.tabs.length &&
          widget.tabs[index].id == row.id) {
        widget.onChoose(index);
      }
    }

    return Semantics(
      key: ValueKey(row.id),
      button: true,
      selected: selected,
      focused: selected && _focused,
      label: [name, ?count, position].join(', '),
      excludeSemantics: true,
      onTap: choose,
      child: Tooltip(
        message: name,
        child: InkWell(
          canRequestFocus: false,
          onTap: choose,
          child: ColoredBox(
            color: selected && _focused ? theme.focusColor : Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.md),
              child: Align(
                child: Container(
                  height: double.infinity,
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: selected ? colors.primary : Colors.transparent,
                        width: 3,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: MetadataLabel(name, style: style)),
                      if (count != null) ...[
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: widget.extent * .4,
                          ),
                          child: Text(
                            count,
                            style: style,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep only the active shelf mounted. A settled swipe requests a new ID
/// through the same parent callback as a tap or keyboard selection.
class _CategorySwipe extends StatefulWidget {
  const _CategorySwipe({
    super.key,
    required this.index,
    required this.shelf,
    required this.onChoose,
  });
  final int index;
  final ShelfTabs shelf;
  final ValueChanged<int> onChoose;

  @override
  State<_CategorySwipe> createState() => _CategorySwipeState();
}

class _CategorySwipeState extends State<_CategorySwipe> {
  late final _pages = PageController(
    initialPage: widget.index,
    keepPage: false,
  );
  List<ShelfTab>? _origin;

  @override
  void didUpdateWidget(_CategorySwipe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shelf.selecting) _origin = null;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shelf = widget.shelf;
    return NotificationListener<ScrollNotification>(
      onNotification: (event) {
        if (event.depth != 0 || !_pages.hasClients) return false;
        if (event is ScrollStartNotification) {
          _origin = shelf.selecting ? null : shelf.tabs;
        }
        if (event is! ScrollEndNotification) return false;
        final origin = _origin;
        _origin = null;
        final index = _pages.page?.round() ?? widget.index;
        if (index == widget.index || index < 0 || index >= shelf.tabs.length) {
          return false;
        }
        final id = origin != null && index < origin.length
            ? origin[index].id
            : null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_pages.hasClients ||
              _pages.page?.round() != index ||
              _pages.position.isScrollingNotifier.value) {
            return;
          }
          final current = widget.shelf;
          if (!shelf.selecting &&
              !current.selecting &&
              index < current.tabs.length &&
              current.tabs[index].id == id &&
              ModalRoute.of(context)?.isCurrent != false) {
            widget.onChoose(index);
          }
          // A denied change leaves the parent ID unchanged. Restore that
          // page if its keyed viewport is still mounted after the rebuild.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _pages.hasClients &&
                _pages.page?.round() == index &&
                !_pages.position.isScrollingNotifier.value) {
              _pages.jumpToPage(widget.index);
            }
          });
          WidgetsBinding.instance.ensureVisualUpdate();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
        return false;
      },
      child: PageView.builder(
        controller: _pages,
        physics: shelf.selecting ? const NeverScrollableScrollPhysics() : null,
        itemCount: shelf.tabs.length,
        itemBuilder: (_, i) =>
            i == widget.index ? shelf.page : const SizedBox.shrink(),
      ),
    );
  }
}
