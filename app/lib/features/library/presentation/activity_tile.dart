part of 'activity_page.dart';

// Never use a visual anchor to recover a selection or approve an action.
typedef _ActivityOffsets = Map<(int, int, double), double>;

/// Inspect only the list's active children when saving a return position.
/// A cached row can be laid out above or below the viewport.
class _ActivityAnchors {
  final _tiles = <_ActivityTileState>{};

  int? firstVisible() {
    int? first;
    for (final tile in _tiles) {
      if (!tile.mounted) continue;
      final index = tile.position;
      if (first != null && index >= first) continue;
      if (tile.top(visibleOnly: true) != null) first = index;
    }
    return first;
  }

  _ActivityOffsets capture() => {
    for (final tile in _tiles)
      if (tile.mounted) tile.identity: ?tile.top(visibleOnly: true),
  };

  // Reading can move the first visit to the top of History. Prefer the
  // earliest surviving neighbour, including one just outside the viewport.
  double? correction(_ActivityOffsets before) {
    double? first;
    double? delta;
    for (final tile in _tiles) {
      if (!tile.mounted) continue;
      final oldTop = before[tile.identity];
      if (oldTop == null || first != null && oldTop >= first) continue;
      final newTop = tile.top(visibleOnly: false);
      if (newTop == null) continue;
      first = oldTop;
      delta = newTop - oldTop;
    }
    return delta;
  }
}

/// Large type and narrow screens keep the full title width by placing the
/// same controls below the metadata. Their order stays consistent for RTL.
class _ActivityTile extends StatefulWidget {
  const _ActivityTile({
    required this.anchors,
    required this.position,
    required this.book,
    required this.event,
    required this.library,
    required this.stamp,
    required this.history,
    required this.resumable,
    required this.selecting,
    required this.selected,
    required this.bookmarked,
    required this.actions,
    required this.focusNode,
    required this.onTap,
    required this.onDetails,
    required this.onLongPress,
  });

  final _ActivityAnchors anchors;
  final int position;
  final Book book;
  final ChapterActivity event;
  final LibraryRepository library;
  final String stamp;
  final bool history, resumable, selecting, selected, bookmarked;
  final List<Widget> actions;
  final FocusNode? focusNode;
  final VoidCallback? onTap, onDetails, onLongPress;

  @override
  State<_ActivityTile> createState() => _ActivityTileState();
}

class _ActivityTileState extends State<_ActivityTile> {
  int get position => widget.position;
  (int, int, double) get identity {
    final event = widget.event;
    return (event.bookId, event.index, event.time);
  }

  double? top({required bool visibleOnly}) {
    final box = context.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final bounds = viewport.paintBounds;
    if (!top.isFinite ||
        visibleOnly &&
            (top >= bounds.bottom || top + box.size.height <= bounds.top)) {
      return null;
    }
    return top;
  }

  @override
  void initState() {
    super.initState();
    widget.anchors._tiles.add(this);
  }

  @override
  void didUpdateWidget(_ActivityTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.anchors, oldWidget.anchors)) {
      oldWidget.anchors._tiles.remove(this);
      widget.anchors._tiles.add(this);
    }
  }

  @override
  void deactivate() {
    widget.anchors._tiles.remove(this);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    widget.anchors._tiles.add(this);
  }

  @override
  Widget build(BuildContext context) {
    final _ActivityTile(
      :book,
      :event,
      :library,
      :stamp,
      :history,
      :resumable,
      :selecting,
      :selected,
      :bookmarked,
      :actions,
      :focusNode,
      :onTap,
      :onDetails,
      :onLongPress,
    ) = widget;
    final colors = Theme.of(context).colorScheme;
    final type = Theme.of(context).textTheme;
    final strings = context.l10n;
    final selectionLabel = selected
        ? strings.selectionRemoveItem
        : strings.selectionAddItem;
    final detailsLabel = selecting
        ? selectionLabel
        : strings.activityViewDetails;
    final muted = !history && event.wasRead && !selected;
    final emphasis = selected ? colors.onSecondaryContainer : colors.primary;
    final scaled = MediaQuery.textScalerOf(context).scale(16);
    final controls = Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: actions,
    );
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          book.title,
          style: type.titleMedium?.copyWith(
            color: selected
                ? colors.onSecondaryContainer
                : muted
                ? colors.onSurfaceVariant
                : colors.onSurface,
            fontWeight: history ? FontWeight.w600 : FontWeight.w500,
          ),
          maxLines: scaled > 20 ? 2 : 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          event.title,
          maxLines: history && scaled <= 20 ? 1 : 2,
          overflow: TextOverflow.ellipsis,
          style: type.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: Space.xs),
        Row(
          children: [
            if (bookmarked) ...[
              Icon(
                Icons.bookmark_rounded,
                size: 16,
                color: emphasis,
                semanticLabel: context.l10n.bookmarked,
              ),
              const SizedBox(width: Space.xs),
            ],
            if (history) ...[
              Icon(Icons.schedule_rounded, size: 14, color: emphasis),
              const SizedBox(width: Space.xs),
            ],
            Flexible(
              child: Text(
                stamp,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: type.bodySmall?.copyWith(
                  color: history && resumable
                      ? emphasis
                      : colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
    return Ink(
      color: selected ? colors.secondaryContainer : Colors.transparent,
      child: Semantics(
        selected: selecting ? selected : null,
        onTapHint: selecting || !resumable
            ? detailsLabel
            : strings.activityGoToChapter,
        child: InkWell(
          focusNode: focusNode,
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              Space.lg,
              Space.sm,
              Space.sm,
              Space.sm,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final stacked =
                    constraints.maxWidth <
                    Space.target +
                        Space.md +
                        actions.length * Space.target +
                        scaled * 10;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        if (constraints.maxWidth >= 164) ...[
                          Tooltip(
                            message: detailsLabel,
                            child: InkWell(
                              onTap: onDetails,
                              child: BookCover(
                                book: book,
                                library: library,
                                width: Space.target,
                              ),
                            ),
                          ),
                          const SizedBox(width: Space.md),
                        ],
                        Expanded(child: info),
                        if (!stacked) controls,
                      ],
                    ),
                    if (stacked) controls,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
