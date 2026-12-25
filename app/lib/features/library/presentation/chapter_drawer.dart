import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_list.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';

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
  final _selected = GlobalKey();
  Timer? _filterDelay;
  bool _searching = false;
  bool _reverse = false;
  bool _anchor = true;
  bool _forceAnchor = false;
  bool _revealPending = true;
  List<int>? _matches;

  @override
  void didUpdateWidget(ChapterDrawer old) {
    super.didUpdateWidget(old);
    if (old.chapters != widget.chapters) _filter();
    if (old.current != widget.current) {
      _forceAnchor = false;
      _revealPending = true;
    }
  }

  void _filter() {
    _filterDelay?.cancel();
    final term = _search.text.trim().toLowerCase();
    _matches = term.isEmpty
        ? null
        : [
            for (final (i, chapter) in widget.chapters.indexed)
              if (chapter.title.toLowerCase().contains(term)) i,
          ];
    _anchor = _matches == null;
  }

  void _applyQuery() {
    if (!mounted) return;
    _resetScroll();
    setState(_filter);
  }

  void _searchChanged(String value) {
    _filterDelay?.cancel();
    if (value.isEmpty || widget.chapters.length < 300) {
      _applyQuery();
    } else {
      _filterDelay = Timer(const Duration(milliseconds: 150), _applyQuery);
    }
  }

  void _resetScroll() {
    _forceAnchor = false;
    _revealPending = true;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _revealWrappedTitle(Duration _) {
    if (!mounted || !_scroll.hasClients || _scroll.offset != 0) return;
    final position = _scroll.position;
    if (position.maxScrollExtent == 0) return;
    final target = _selected.currentContext?.findRenderObject();
    if (target == null) {
      // Long preceding titles pushed this row beyond the lazy build range.
      setState(() => _forceAnchor = true);
    } else {
      unawaited(
        position.ensureVisible(
          target,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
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
      // A centered sliver reserves space even when there are too few
      // preceding rows to fill it. Let short lists flow from the header.
      const alignment = .3;
      final height = constraints.maxHeight;
      final enoughBefore = anchor * Space.target >= height * alignment;
      final useAnchor =
          anchor > 0 &&
          (_forceAnchor || count * Space.target > height && enoughBefore);
      if (_revealPending && !useAnchor && anchor > 0) {
        WidgetsBinding.instance.addPostFrameCallback(_revealWrappedTitle);
      }
      _revealPending = false;
      return ChapterList(
        controller: _scroll,
        padding: EdgeInsets.zero,
        count: count,
        anchor: useAnchor ? anchor : null,
        anchorPosition: enoughBefore ? alignment : 0,
        row: row,
      );
    },
  );

  void _locate() {
    FocusScope.of(context).unfocus();
    _resetScroll();
    setState(() {
      if (_filterDelay?.isActive == true) _filter();
      if (_matches?.contains(widget.current) == false) {
        _search.clear();
        _matches = null;
      }
      _anchor = true;
    });
  }

  @override
  void dispose() {
    _filterDelay?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final contrast =
        MediaQuery.highContrastOf(context) ||
        colors.surface == colors.surfaceContainerHighest;
    final gold = ReaderDesign.swatch(
      theme.brightness == Brightness.dark ? Palette.goldDark : Palette.gold,
      theme.brightness,
    );
    final accent = contrast ? colors.onSurface : gold.primary;
    final paper = contrast
        ? colors.surface
        : Color.alphaBlend(gold.primary.withValues(alpha: .025), gold.surface);
    final count = _matches?.length ?? widget.chapters.length;
    int position(int i) => _reverse ? count - 1 - i : i;
    final current = _anchor
        ? _matches?.indexOf(widget.current) ?? widget.current
        : -1;
    final anchor = current < 0 ? 0 : position(current);
    return Drawer(
      width: (MediaQuery.sizeOf(context).width * .825).clamp(0.0, 420.0),
      shape: const RoundedRectangleBorder(),
      backgroundColor: paper,
      semanticLabel: s.content,
      child: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: kToolbarHeight,
              child: Row(
                children: [
                  IconButton(
                    tooltip: _searching ? s.closeSearch : s.searchChapters,
                    icon: Icon(
                      _searching ? Icons.close_rounded : Icons.search_rounded,
                    ),
                    onPressed: () {
                      _resetScroll();
                      setState(() {
                        _searching = !_searching;
                        _search.clear();
                        _filter();
                      });
                    },
                  ),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: MediaQuery.sizeOf(context).width >= 380
                            ? Space.target
                            : 0,
                      ),
                      child: Text(
                        s.content,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: s.bookJump,
                    icon: const Icon(Icons.location_on_rounded),
                    onPressed: _locate,
                  ),
                  IconButton(
                    tooltip: s.reverseChapterOrder,
                    icon: Icon(
                      Icons.sort_rounded,
                      color: _reverse ? accent : null,
                    ),
                    onPressed: () {
                      _resetScroll();
                      setState(() => _reverse = !_reverse);
                    },
                  ),
                ],
              ),
            ),
            if (_searching)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  autofocus: true,
                  controller: _search,
                  decoration: InputDecoration(
                    labelText: s.searchChapters,
                    isDense: true,
                  ),
                  onChanged: _searchChanged,
                  onSubmitted: (_) => _applyQuery(),
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: count == 0
                  ? Center(child: Text(s.noMatchesFound))
                  : _list(
                      count: count,
                      anchor: anchor,
                      row: (context, pos) {
                        final mapped = position(pos);
                        final i = _matches?[mapped] ?? mapped;
                        final chapter = widget.chapters[i];
                        final active = i == widget.current;
                        final marked = widget.marks?[i] ?? chapter.bookmarked;
                        final enabled =
                            widget.onSelect != null &&
                            (widget.canOpen?.call(i) ?? true);
                        final muted = chapter.wasRead || !enabled;
                        final titleColor = active
                            ? accent
                            : muted && !contrast
                            ? colors.onSurface.withValues(alpha: .60)
                            : colors.onSurface;
                        return Material(
                          key: ValueKey(i),
                          color: active || chapter.wasRead
                              ? accent.withValues(alpha: active ? .06 : .085)
                              : Colors.transparent,
                          child: ListTile(
                            key: active ? _selected : null,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: Space.lg,
                            ),
                            minVerticalPadding: Space.md,
                            selected: active,
                            enabled: enabled,
                            leading: _searching
                                ? Text(s.formatNumber(i + 1))
                                : null,
                            title: Text(
                              chapter.title.isEmpty
                                  ? s.bookOrdinal(s.formatNumber(i + 1))
                                  : chapter.title,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: titleColor,
                                height: 1.5,
                                fontWeight: active
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              ),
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
                                  CircleAvatar(
                                    radius: 12,
                                    backgroundColor: accent.withValues(
                                      alpha: .22,
                                    ),
                                    child: Icon(
                                      Icons.check_circle_rounded,
                                      color: accent,
                                      size: 16,
                                      semanticLabel: s.offline,
                                    ),
                                  )
                                else
                                  Icon(
                                    Icons.cloud_outlined,
                                    size: 20,
                                    semanticLabel: s.activityUnavailable,
                                  ),
                              ],
                            ),
                            onTap: !enabled
                                ? null
                                : () {
                                    Scaffold.of(context).closeDrawer();
                                    widget.onSelect!(i);
                                  },
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
