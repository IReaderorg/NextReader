import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_list.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import 'chapter_actions/chapter_view.dart';

/// Both reading modes use the original chapter ordinal, even in search results.
class ChapterDrawer extends StatefulWidget {
  const ChapterDrawer({
    super.key,
    required this.chapters,
    required this.current,
    required this.onSelect,
    this.marks,
    this.canOpen,
  });

  final List<ChapterInfo> chapters;
  final int current;
  final List<bool>? marks;
  final bool Function(int)? canOpen;
  final ValueChanged<int>? onSelect;

  @override
  State<ChapterDrawer> createState() => _ChapterDrawerState();
}

class _ChapterDrawerState extends State<ChapterDrawer> {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _rowFocus = FocusNode();
  final _listFocus = FocusNode();

  Timer? _filterDelay;
  ChapterSearch? _pending;
  ChapterSearch? _completed;
  List<int>? _prepared;
  List<int>? _matches;
  bool _searching = false;
  bool _reverse = false;
  bool _locateAfterSearch = false;
  bool _focusAfterSearch = false;
  bool _selecting = false;

  // Anchor in source order within the current results. A null anchor starts
  // at the first displayed result, including when the order is reversed.
  int? _anchor;
  GlobalKey _target = GlobalKey();
  bool _forceAnchor = false;
  bool _revealPending = true;
  bool _focusOnReveal = true;

  @override
  void initState() {
    super.initState();
    _anchor = widget.current;
  }

  @override
  void didUpdateWidget(ChapterDrawer old) {
    super.didUpdateWidget(old);
    if (!identical(old.chapters, widget.chapters)) {
      _forgetResults();
      _applyQuery();
    } else if (old.current != widget.current && _matches == null) {
      _positionAt(widget.current);
    }
  }

  void _positionAt(int? index, {bool focus = false}) {
    _anchor = index;
    // Replace just the lazy viewport. Its old offset, ballistic scroll and
    // pending reveal must not carry across a change of order or chapter.
    _target = GlobalKey();
    _forceAnchor = false;
    _revealPending = true;
    _focusOnReveal = focus;
  }

  void _forgetResults() {
    _completed = null;
    _prepared = null;
    _matches = null;
  }

  void _applyQuery() {
    _filterDelay?.cancel();
    _locateAfterSearch = _focusAfterSearch = false;
    _pending = null;
    final query = _completed?.refine(_search.text) ?? ChapterSearch(_search.text);
    final rows = widget.chapters;
    if (query.term.isEmpty) {
      _forgetResults();
      _positionAt(widget.current);
    } else if (identical(query, _completed) || query.pattern == null ||
        !ChapterSearch.defer(rows.length, query.term)) {
      // Reverting a pending edit can reuse the last complete result directly.
      final order = _prepared ??= const ChapterView().prepare(rows);
      _matches = query.results(rows, order);
      _completed = query;
      _positionAt(null);
    } else {
      _pending = query;
      _filterDelay = Timer(ChapterSearch.delay, () => _scan(query));
    }
  }

  void _searchChanged(String _) {
    final wasPending = _pending != null;
    _applyQuery();
    if (!wasPending || _pending == null) setState(() {});
  }

  Future<void> _scan(ChapterSearch query) async {
    if (!mounted || !identical(query, _pending)) return;
    final rows = widget.chapters;
    final order = _prepared ??= const ChapterView().prepare(rows);
    bool current() => mounted && identical(query, _pending) &&
        identical(rows, widget.chapters) && identical(order, _prepared);
    final hits = await query.scan(
      rows,
      order,
      current: current,
      yieldFrame: () => WidgetsBinding.instance.endOfFrame,
    );
    if (hits == null || !current()) return;
    setState(() {
      _pending = null;
      _completed = query;
      _matches = hits;
      if (_locateAfterSearch) {
        _locateCurrent();
      } else {
        _positionAt(null, focus: _focusAfterSearch);
      }
    });
  }

  void _showSearch() {
    if (!_searching) setState(() => _searching = true);
    _searchFocus.requestFocus();
  }

  void _clearSearch({bool close = false}) {
    _search.clear();
    setState(() {
      _searching = !close;
      _applyQuery();
      _focusOnReveal = close;
    });
    if (!close) _searchFocus.requestFocus();
  }

  void _submit({bool locate = false}) {
    _searchFocus.unfocus();
    final pending = _pending;
    if (pending != null) {
      _locateAfterSearch = locate;
      _focusAfterSearch = true;
      if (_filterDelay?.isActive == true) {
        _filterDelay!.cancel();
        unawaited(_scan(pending));
      }
      return;
    }
    setState(() {
      if (locate || _matches == null) {
        _locateCurrent();
      } else {
        _positionAt(null, focus: true);
      }
    });
  }

  void _locateCurrent() {
    final matches = _matches;
    if (matches != null) {
      // Hits stay in source order. Reversing only changes the display mapping.
      // Locate a late chapter without walking every previous search hit.
      var first = 0;
      var end = matches.length;
      while (first < end) {
        final middle = (first + end) ~/ 2;
        if (matches[middle] < widget.current) {
          first = middle + 1;
        } else {
          end = middle;
        }
      }
      if (first < matches.length && matches[first] == widget.current) {
        _positionAt(first, focus: true);
        return;
      }
      _search.clear();
      _forgetResults();
    }
    _positionAt(widget.current, focus: true);
  }

  void _select(int index, GlobalKey view) {
    final select = widget.onSelect;
    if (!mounted || select == null || _pending != null || view != _target) {
      return;
    }
    if (widget.canOpen?.call(index) == false) return;
    final scaffold = Scaffold.of(context);
    if (_selecting && !scaffold.isDrawerOpen) return;
    _selecting = true;
    scaffold.closeDrawer();
    select(index);
  }

  void _reveal(GlobalKey view) {
    if (!mounted || view != _target || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (position.pixels != 0 || !position.hasContentDimensions) return;
    final target = view.currentContext?.findRenderObject();
    if (target == null) {
      // Wrapped titles can put an early chapter outside the build window.
      // Anchor directly there instead of measuring all preceding titles.
      if (!_forceAnchor && position.maxScrollExtent > 0) {
        setState(() {
          _forceAnchor = true;
          _revealPending = true;
        });
      }
      return;
    }
    if (_focusOnReveal && !_searchFocus.hasFocus) {
      (_rowFocus.canRequestFocus ? _rowFocus : _listFocus).requestFocus();
    }
    if (target.attached &&
        (position.maxScrollExtent > 0 || position.minScrollExtent < 0)) {
      final tall = target is RenderBox &&
          target.hasSize &&
          target.size.height >= position.viewportDimension;
      unawaited(
        position.ensureVisible(
          target,
          alignmentPolicy: tall
              ? ScrollPositionAlignmentPolicy.explicit
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    }
  }

  Widget _list({
    required int count,
    required int anchor,
    required IndexedWidgetBuilder row,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final height = constraints.maxHeight;
      if (height <= 0) return const SizedBox.shrink();
      // Short lists start at the top. Wrapped titles that don't actually fit
      // get a second pass only if the selected tile was outside the cache.
      final fits = count * Space.target <= height;
      final useAnchor = anchor > 0 && (!fits || _forceAnchor);
      // Build directly around the selected row even near the beginning.
      // Leave at least one touch target below its origin on small viewports.
      final before = anchor * Space.target;
      final after = (count - anchor) * Space.target;
      final offset = math.min(
        before,
        math.max(height - after, math.min(height * .3, height - Space.target)),
      );
      final fraction = fits ? 0.0 : (offset / height).clamp(0.0, 1.0);
      final view = _target;
      if (_revealPending) {
        _revealPending = false;
        WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(view));
      }
      return CallbackShortcuts(
        bindings: {
          for (final end in [false, true])
            SingleActivator(
              end ? LogicalKeyboardKey.end : LogicalKeyboardKey.home,
            ): () => setState(() {
              _positionAt(end == _reverse ? 0 : count - 1, focus: true);
            }),
        },
        child: Focus(
          focusNode: _listFocus,
          skipTraversal: true,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: Scrollbar(
              controller: _scroll,
              interactive: true,
              child: ChapterList(
                key: ValueKey((view, _forceAnchor)),
                controller: _scroll,
                padding: EdgeInsets.zero,
                count: count,
                anchor: useAnchor ? anchor : null,
                anchorPosition: fraction,
                row: row,
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    _filterDelay?.cancel();
    _searchFocus.dispose();
    _rowFocus.dispose();
    _listFocus.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Widget _toolbar(BuildContext context, int count) {
    final s = context.l10n;
    final theme = Theme.of(context);
    return SizedBox(
      height: kToolbarHeight,
      child: Row(
        children: [
          IconButton(
            tooltip: _searching ? s.closeSearch : s.searchChapters,
            icon: Icon(_searching ? Icons.close_rounded : Icons.search_rounded),
            onPressed: _searching ? () => _clearSearch(close: true) : _showSearch,
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: !_searching && MediaQuery.sizeOf(context).width >= 380
                    ? Space.target
                    : 0,
              ),
              child: Semantics(
                liveRegion: _searching && _pending == null,
                header: true,
                child: Text(
                  _pending != null
                      ? s.loading
                      : _matches == null
                      ? s.content
                      : s.bookCount(count),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: s.bookJump,
            icon: const Icon(Icons.location_on_rounded),
            onPressed: widget.current >= 0 && widget.current < widget.chapters.length
                ? () => _submit(locate: true)
                : null,
          ),
          IconButton(
            tooltip: s.reverseChapterOrder,
            icon: const Icon(Icons.sort_rounded),
            selectedIcon: Transform.flip(
              flipY: true,
              child: Icon(Icons.sort_rounded, color: theme.colorScheme.primary),
            ),
            isSelected: _reverse,
            onPressed: () => setState(() {
              _reverse = !_reverse;
              _positionAt(_anchor);
            }),
          ),
        ],
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final s = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
      child: TextField(
        controller: _search,
        focusNode: _searchFocus,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          labelText: s.searchChapters,
          hintText: s.chapterSearchHint,
          hintMaxLines: 2,
          isDense: true,
          suffixIcon: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _search,
            builder: (_, value, _) => value.text.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: s.clearSearch,
                    icon: const Icon(Icons.clear_rounded),
                    onPressed: () => _clearSearch(),
                  ),
          ),
        ),
        onChanged: _searchChanged,
        onSubmitted: (_) => _submit(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final contrast =
        MediaQuery.highContrastOf(context) ||
        colors.surface == colors.surfaceContainerHighest;
    final accent = contrast ? colors.onSurface : colors.primary;
    final ordinary = theme.textTheme.bodyLarge?.copyWith(
      color: colors.onSurface,
      height: 1.5,
      fontWeight: FontWeight.normal,
    );
    final currentStyle = ordinary?.copyWith(
      color: accent,
      fontWeight: FontWeight.w600,
    );
    final readStyle = contrast
        ? ordinary
        : ordinary?.copyWith(color: colors.onSurfaceVariant);
    final selectedFill = accent.withValues(alpha: .06);
    final readFill = accent.withValues(alpha: .085);
    final offline = SizedBox.square(
      dimension: 24,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: accent.withValues(alpha: .22),
        ),
        child: Icon(
          Icons.check_circle_rounded,
          color: accent,
          size: 16,
          semanticLabel: s.offline,
        ),
      ),
    );
    final rows = widget.chapters;
    final marks = widget.marks;
    final view = _target;
    final matches = _matches;
    final reverse = _reverse;
    final count = matches?.length ?? rows.length;
    int position(int i) => reverse ? count - 1 - i : i;
    final target = _anchor;
    final anchor = target == null || target < 0 || target >= count
        ? 0
        : position(target);

    Widget row(BuildContext context, int pos) {
      final mapped = position(pos);
      final i = matches?[mapped] ?? mapped;
      final chapter = rows[i];
      final active = i == widget.current;
      final marked = marks != null && i < marks.length
          ? marks[i]
          : chapter.bookmarked;
      final enabled = widget.onSelect != null && (widget.canOpen?.call(i) ?? true);
      final muted = chapter.wasRead || !enabled;
      return ColoredBox(
        key: ValueKey(i),
        color: active
            ? selectedFill
            : chapter.wasRead
            ? readFill
            : Colors.transparent,
        child: ListTile(
          key: pos == anchor ? view : null,
          focusNode: pos == anchor ? _rowFocus : null,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg),
          minTileHeight: Space.target,
          minVerticalPadding: Space.md,
          minLeadingWidth: 0,
          horizontalTitleGap: Space.md,
          selected: active,
          enabled: enabled,
          leading: _searching && chapter.title.isNotEmpty
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: Space.target),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(s.formatNumber(i + 1)),
                  ),
                )
              : null,
          title: Text(
            chapter.title.isEmpty
                ? s.bookOrdinal(s.formatNumber(i + 1))
                : chapter.title,
            style: active
                ? currentStyle
                : muted
                ? readStyle
                : ordinary,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (marked)
                Icon(
                  Icons.bookmark_rounded,
                  size: 18,
                  color: accent,
                  semanticLabel: s.bookmarked,
                ),
              if (chapter.available)
                offline
              else
                Icon(
                  Icons.cloud_outlined,
                  size: 20,
                  semanticLabel: s.activityUnavailable,
                ),
            ],
          ),
          onTap: enabled ? () => _select(i, view) : null,
        ),
      );
    }

    return Drawer(
      width: (MediaQuery.sizeOf(context).width * .825).clamp(0.0, 420.0),
      shape: const RoundedRectangleBorder(),
      backgroundColor:
          DrawerTheme.of(context).backgroundColor ?? colors.surface,
      semanticLabel: s.content,
      child: SafeArea(
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _showSearch,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                _showSearch,
            if (!_searching)
              const SingleActivator(LogicalKeyboardKey.slash): _showSearch,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (_searching) {
                _clearSearch(close: true);
              } else {
                Scaffold.of(context).closeDrawer();
              }
            },
          },
          child: Focus(
            autofocus: true,
            skipTraversal: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _toolbar(context, count),
                if (_searching) _searchField(context),
                const Divider(height: 1),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: _searching
                          ? MediaQuery.viewInsetsOf(context).bottom
                          : 0,
                    ),
                    child: count == 0
                        ? Center(
                            child: Text(
                              _pending == null ? s.noMatchesFound : s.loading,
                            ),
                          )
                        : IgnorePointer(
                            ignoring: _pending != null,
                            child: _list(count: count, anchor: anchor, row: row),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
