import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart' show notify;
import 'package:omnira/design/theme.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../../../security/security_controller.dart';
import '../../domain/library.dart';
import '../selection_shortcut.dart';
import 'chapter_transfers.dart';
import 'chapter_view.dart';

enum ChapterAction {
  read,
  unread,
  previous,
  bookmark,
  unbookmark,
  download,
  translate,
  remove,
  dates,
}

enum _SelectionAction { all, range, invert, between }

AppBar chapterSelectionBar(
  BuildContext context, {
  required int count,
  required bool busy,
  bool loading = false,
  int? visibleCount,
  double? availableWidth,
  VoidCallback? onRange,
  required VoidCallback close,
  required VoidCallback selectAll,
  required VoidCallback invert,
  required VoidCallback between,
}) {
  final strings = context.l10n;
  final canSelect = !busy && !loading;
  final width = availableWidth ?? MediaQuery.sizeOf(context).width;
  final scaler = MediaQuery.textScalerOf(context);
  final compact = width < 400 || scaler.scale(16) > 20;
  // Keep the selected count readable alongside the close and overflow
  // targets. Move actions into the same menu only when they no longer fit.
  final room = width - kToolbarHeight - 2 * Space.xs - scaler.scale(56);
  final constrained = availableWidth != null && compact;
  final rangeInMenu = constrained && onRange != null && room < 3 * Space.target;
  final allInMenu = constrained && room < 2 * Space.target;
  final scope = visibleCount == null
      ? MaterialLocalizations.of(context).selectedRowCountTitle(count)
      : strings.bookFlowSelectionScope(count, visibleCount);
  return AppBar(
    titleSpacing: Space.xs,
    leading: IconButton(
      tooltip: strings.deselectAll,
      icon: const Icon(Icons.close_rounded),
      onPressed: busy ? null : close,
    ),
    title: Semantics(
      liveRegion: true,
      label: scope,
      excludeSemantics: true,
      child: Tooltip(
        message: scope,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            visibleCount == null
                ? strings.formatNumber(count)
                : '${strings.formatNumber(count)} / ${strings.formatNumber(visibleCount)}',
            textDirection: TextDirection.ltr,
          ),
        ),
      ),
    ),
    actions: [
      if (!allInMenu)
        IconButton(
          tooltip: strings.selectAll,
          icon: const Icon(Icons.select_all_rounded),
          onPressed: canSelect ? selectAll : null,
        ),
      if (onRange != null && !rangeInMenu)
        IconButton(
          tooltip: strings.bookFlowSelectRange,
          icon: const Icon(Icons.linear_scale_rounded),
          onPressed: canSelect ? onRange : null,
        ),
      if (compact)
        PopupMenuButton<_SelectionAction>(
          enabled: canSelect,
          onSelected: (action) {
            switch (action) {
              case _SelectionAction.all:
                selectAll();
              case _SelectionAction.range:
                onRange?.call();
              case _SelectionAction.invert:
                invert();
              case _SelectionAction.between:
                between();
            }
          },
          itemBuilder: (_) => [
            if (allInMenu)
              PopupMenuItem(
                value: _SelectionAction.all,
                child: Text(strings.selectAll),
              ),
            if (rangeInMenu)
              PopupMenuItem(
                value: _SelectionAction.range,
                child: Text(strings.bookFlowSelectRange),
              ),
            PopupMenuItem(
              value: _SelectionAction.invert,
              child: Text(strings.invertSelection),
            ),
            PopupMenuItem(
              value: _SelectionAction.between,
              enabled: count >= 2,
              child: Text(strings.selectBetween),
            ),
          ],
        )
      else ...[
        IconButton(
          tooltip: strings.invertSelection,
          icon: const Icon(Icons.flip_to_back_rounded),
          onPressed: canSelect ? invert : null,
        ),
        IconButton(
          tooltip: strings.selectBetween,
          icon: const Icon(Icons.unfold_more_rounded),
          onPressed: canSelect && count >= 2 ? between : null,
        ),
      ],
    ],
  );
}

class ChapterActionBar extends StatefulWidget {
  const ChapterActionBar({
    super.key,
    required this.rows,
    required this.selected,
    required this.mapped,
    required this.onAction,
    this.onExportEpub,
    this.selectionRevision,
    this.toggledIndex,
  });
  final List<ChapterInfo> rows;
  final Set<int> selected;
  final Set<int> mapped;
  final ValueChanged<ChapterAction>? onAction;
  final VoidCallback? onExportEpub;

  /// Increment for every mutation. Supply an index only for a single toggle.
  /// A new chapter snapshot must replace the rows or mapping instance.
  final int? selectionRevision;
  final int? toggledIndex;

  @override
  State<ChapterActionBar> createState() => _ChapterActionBarState();
}

class _ChapterActionBarState extends State<ChapterActionBar> {
  int _count = 0;
  int _read = 0;
  int _bookmarked = 0;
  int _offline = 0;
  int _downloadable = 0;
  int _removable = 0;
  bool _reviewing = false;

  Future<void> _reviewDownload() async {
    final before = widget;
    final submit = before.onAction;
    if (_reviewing ||
        submit == null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true || security?.busy == true) return;
    final session = security?.coverSession;
    final access = security?.artRevision;
    // Book Details supplies a revision for its mutable selection. Only other
    // callers without that guard need a snapshot of the actual ordinals.
    final snapshot = before.selectionRevision == null
        ? before.selected.toSet()
        : null;
    final s = context.l10n;
    _reviewing = true;
    try {
      final approved = await reviewLargeChapterDownload(
        context,
        s.downloadChapters,
        s.bookFlowSelectedDownload(_downloadable, _count),
      );
      if (!approved ||
          !mounted ||
          ModalRoute.isCurrentOf(context) != true ||
          !identical(security, SecurityScope.maybeOf(context)) ||
          security?.coverSession != session ||
          security?.artRevision != access ||
          security?.sealed == true ||
          security?.busy == true) {
        return;
      }
      if (widget.onAction == null ||
          before.selectionRevision != widget.selectionRevision ||
          !identical(before.rows, widget.rows) ||
          !identical(before.mapped, widget.mapped) ||
          snapshot != null && !setEquals(snapshot, widget.selected)) {
        notify(context, context.l10n.downloadChanged);
        return;
      }
      // The original callback also guards the query and catalog generation.
      submit(ChapterAction.download);
    } finally {
      _reviewing = false;
    }
  }

  void _adjust(int index, int delta) {
    final row = widget.rows[index];
    _count += delta;
    if (row.wasRead) _read += delta;
    if (row.bookmarked) _bookmarked += delta;
    if (row.available) {
      _offline += delta;
      if (widget.mapped.contains(index)) _removable += delta;
    } else if (widget.mapped.contains(index)) {
      _downloadable += delta;
    }
  }

  void _recount() {
    _count = _read = _bookmarked = _offline = _downloadable = _removable = 0;
    for (final index in widget.selected) {
      if (index >= 0 && index < widget.rows.length) _adjust(index, 1);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.selectionRevision != null) _recount();
  }

  @override
  void didUpdateWidget(ChapterActionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final revision = widget.selectionRevision;
    if (revision == null) return;
    final previous = oldWidget.selectionRevision;
    if (previous != null &&
        identical(oldWidget.rows, widget.rows) &&
        identical(oldWidget.mapped, widget.mapped)) {
      // The parent can mutate the same set in place. Compare against the
      // accumulated count, never against oldWidget.selected.
      if (revision == previous && _count == widget.selected.length) return;
      final index = widget.toggledIndex;
      if (revision == previous + 1 &&
          index != null &&
          index >= 0 &&
          index < widget.rows.length) {
        final delta = widget.selected.contains(index) ? 1 : -1;
        if (_count + delta == widget.selected.length) {
          _adjust(index, delta);
          return;
        }
      }
    }
    _recount();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.selectionRevision == null) _recount();
    final strings = context.l10n;
    final onAction = widget.onAction;
    final single = widget.selected.length == 1 ? widget.selected.single : null;
    final chapter = single != null && single >= 0 && single < widget.rows.length
        ? widget.rows[single]
        : null;
    Widget action(ChapterAction item, IconData icon, String tooltip) =>
        IconButton(
          key: ValueKey(item),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          tooltip: tooltip,
          icon: Icon(
            icon,
            color: item == ChapterAction.remove && onAction != null
                ? Theme.of(context).colorScheme.error
                : null,
          ),
          onPressed: onAction == null
              ? null
              : item == ChapterAction.download &&
                    _downloadable >= largeChapterDownload
              ? _reviewDownload
              : () => onAction(item),
        );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xs),
              child: Wrap(
                alignment: WrapAlignment.spaceEvenly,
                children: [
                  if (_downloadable > 0)
                    action(
                      ChapterAction.download,
                      Icons.download_outlined,
                      _count == 1
                          ? strings.download
                          : '${strings.download}\n${strings.bookFlowSelectedDownload(_downloadable, _count)}',
                    ),
                  if (_bookmarked < _count)
                    action(
                      ChapterAction.bookmark,
                      Icons.bookmark_add_outlined,
                      strings.bookmark,
                    ),
                  if (_bookmarked > 0)
                    action(
                      ChapterAction.unbookmark,
                      Icons.bookmark_remove_outlined,
                      strings.readerRemoveBookmark,
                    ),
                  if (_read < _count)
                    action(
                      ChapterAction.read,
                      Icons.done_rounded,
                      strings.markAsRead,
                    ),
                  if (_read > 0)
                    action(
                      ChapterAction.unread,
                      Icons.remove_done_rounded,
                      strings.markAsUnread,
                    ),
                  action(
                    ChapterAction.previous,
                    Icons.playlist_add_check_rounded,
                    strings.markPreviousAsRead,
                  ),
                  if (_offline > 0)
                    action(
                      ChapterAction.translate,
                      Icons.translate_rounded,
                      strings.translate,
                    ),
                  if (widget.onExportEpub != null)
                    IconButton(
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      tooltip: strings.bookFlowEpubSelected,
                      icon: const Icon(Icons.ios_share_rounded),
                      onPressed: onAction == null ? null : widget.onExportEpub,
                    ),
                  if (chapter != null &&
                      (_chapterDate(chapter, uploaded: true) != null ||
                          _chapterDate(chapter, uploaded: false) != null))
                    action(
                      ChapterAction.dates,
                      Icons.date_range_rounded,
                      strings.bookFlowChapterDates,
                    ),
                  if (_removable > 0)
                    action(
                      ChapterAction.remove,
                      Icons.delete_outline_rounded,
                      _count == 1
                          ? strings.deleteContent
                          : strings.bookFlowSelectedRemoval(_removable, _count),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

DateTime? _chapterDate(ChapterInfo info, {required bool uploaded}) {
  final seconds = uploaded ? null : ChapterView.fetchedSeconds(info.addedAt);
  final ms = uploaded
      ? info.uploadedAtMs
      : seconds == null
      ? null
      : (seconds * 1000).round();
  if (ms == null || ms <= 0 || ms > 253402300799999) return null;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

Future<void> showChapterDates(
  BuildContext context,
  int index,
  ChapterInfo info,
) {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final access = security?.artRevision;
  return showDialog<void>(
    context: context,
    builder: (context) {
      final owner = SecurityScope.maybeOf(context);
      final s = context.l10n;
      final local = MaterialLocalizations.of(context);
      final style = Theme.of(context).textTheme;
      final wide =
          MediaQuery.sizeOf(context).width >= 520 &&
          MediaQuery.textScalerOf(context).scale(16) <= 21;
      Widget field(String label, DateTime? date) => MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: style.titleSmall),
            const SizedBox(height: Space.xs),
            if (date == null)
              Text(s.unknown)
            else ...[
              Text(local.formatFullDate(date)),
              Text(
                local.formatTimeOfDay(
                  TimeOfDay.fromDateTime(date),
                  alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(
                    context,
                  ),
                ),
              ),
            ],
          ],
        ),
      );
      final uploaded = field(
        s.bookDateUploaded,
        _chapterDate(info, uploaded: true),
      );
      final fetched = field(
        s.shelfDateFetched,
        _chapterDate(info, uploaded: false),
      );
      final current =
          identical(owner, security) &&
          owner?.coverSession == session &&
          owner?.artRevision == access &&
          owner?.sealed != true;
      return AlertDialog(
        scrollable: true,
        title: Text(s.bookFlowChapterDates),
        content: !current
            ? Text(s.bookUnavailable)
            : SizedBox(
                width: 440,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.bookOrdinal(s.formatNumber(index + 1)),
                      style: style.titleMedium,
                    ),
                    if (info.title.trim().isNotEmpty)
                      Text(
                        info.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: Space.lg),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: uploaded),
                          const SizedBox(width: Space.lg),
                          Expanded(child: fetched),
                        ],
                      )
                    else ...[
                      uploaded,
                      const SizedBox(height: Space.lg),
                      fetched,
                    ],
                  ],
                ),
              ),
        actions: [
          TextButton(
            onPressed: () {
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.pop(context);
              }
            },
            child: Text(s.close),
          ),
        ],
      );
    },
  );
}

class ChapterRow extends StatelessWidget {
  const ChapterRow({
    super.key,
    required this.index,
    required this.info,
    required this.current,
    required this.mapped,
    required this.selected,
    required this.selecting,
    required this.numbersOnly,
    this.revealed = false,
    this.highlight,
    this.matchNumber = false,
    this.showUpload = false,
    this.showFetched = false,
    this.linkedBook = false,
    this.extend,
    required this.open,
    required this.select,
    required this.transfer,
  });
  final int index;
  final ChapterInfo info;
  final bool current, mapped, selected, selecting, numbersOnly;
  final bool revealed;
  final VoidCallback? open, select, transfer, extend;
  final RegExp? highlight;
  final bool matchNumber, showUpload, showFetched, linkedBook;

  Widget _label(BuildContext context, String label, bool activeCurrent) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = activeCurrent
        ? theme.textTheme.bodyLarge?.copyWith(
            color: colors.onPrimaryContainer,
            fontWeight: FontWeight.w600,
          )
        : info.wasRead && !selected
        ? theme.textTheme.bodyLarge?.copyWith(color: colors.onSurfaceVariant)
        : null;
    final matcher = highlight;
    if (matcher == null && !matchNumber) {
      return Text(
        label,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final mark = TextStyle(
      backgroundColor: colors.tertiaryContainer,
      color: colors.onTertiaryContainer,
      fontWeight: FontWeight.bold,
    );
    final spans = <TextSpan>[];
    var start = 0;
    if (matcher != null) {
      // Only visible rows build spans. Bound work for long chapter titles.
      for (final match in matcher.allMatches(label).take(16)) {
        if (start < match.start) {
          spans.add(TextSpan(text: label.substring(start, match.start)));
        }
        spans.add(TextSpan(text: match.group(0), style: mark));
        start = match.end;
      }
    }
    if (start < label.length) {
      spans.add(
        TextSpan(
          text: label.substring(start),
          style: start == 0 && matchNumber ? mark : null,
        ),
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      semanticsLabel: label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final number = strings.formatNumber(index + 1);
    final colors = Theme.of(context).colorScheme;
    final stamp = showUpload || showFetched
        ? _chapterDate(info, uploaded: showUpload)
        : null;
    final date = stamp == null
        ? null
        : MaterialLocalizations.of(context).formatCompactDate(stamp);
    final ordinalOnly =
        info.title.isEmpty ||
        (numbersOnly && (highlight == null || matchNumber));
    final label = ordinalOnly ? strings.bookOrdinal(number) : info.title;
    final activeCurrent = !selecting && current;
    final accent = activeCurrent
        ? colors.onPrimaryContainer
        : selecting && selected
        ? colors.onSecondaryContainer
        : colors.onSurfaceVariant;

    Widget? leading() {
      if (selecting) {
        return Semantics(
          checked: selected,
          child: Icon(
            selected ? Icons.check_circle_rounded : Icons.circle_outlined,
            color: accent,
          ),
        );
      }
      if (activeCurrent) {
        return SizedBox(
          width: 28,
          child: Center(
            child: Icon(
              Icons.play_arrow_rounded,
              size: 20,
              color: colors.primary,
            ),
          ),
        );
      }
      if (ordinalOnly) return null;
      return SizedBox(
        width: 28,
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              number,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: accent),
            ),
          ),
        ),
      );
    }

    final unmatched = linkedBook && !mapped;
    final statusStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: accent);
    final details = [
      ?date,
      if (info.available)
        strings.offline
      else if (!mapped)
        strings.bookFlowMissingChapter,
      if (unmatched) strings.bookFlowUnmapped,
    ];

    // Keep the entire subtitle available to the row's long-press gesture.
    Widget statusIcon(IconData icon) => Icon(icon, size: 16, color: accent);

    final compact = MediaQuery.sizeOf(context).width < Space.tablet;
    Widget tile(FocusNode row) => Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 1 : 2),
      child: ListTile(
        focusNode: row,
        minTileHeight: compact ? Space.target : null,
        contentPadding: EdgeInsetsDirectional.fromSTEB(
          compact ? Space.xs : Space.sm,
          compact ? 0 : Space.xs,
          Space.xs,
          compact ? 0 : Space.xs,
        ),
        horizontalTitleGap: compact ? Space.xs : Space.sm,
        minLeadingWidth: 28,
        shape: revealed && !activeCurrent
            ? RoundedRectangleBorder(
                borderRadius: Space.control,
                side: BorderSide(color: colors.primary),
              )
            : const RoundedRectangleBorder(borderRadius: Space.control),
        selected: selecting ? selected : current,
        selectedTileColor: selecting
            ? colors.secondaryContainer
            : colors.primaryContainer.withValues(alpha: 0.45),
        selectedColor: accent,
        title: !ordinalOnly && selecting
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    flex: 1,
                    fit: FlexFit.loose,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        number,
                        style: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(color: accent),
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Flexible(
                    flex: 4,
                    child: _label(context, label, activeCurrent),
                  ),
                ],
              )
            : _label(context, label, activeCurrent),
        subtitle: details.isEmpty && !info.wasRead && !info.bookmarked
            ? null
            : Semantics(
                excludeSemantics: true,
                label: [
                  if (date != null)
                    showUpload
                        ? strings.bookDateUploaded
                        : strings.shelfDateFetched,
                  ...details,
                  if (info.wasRead) strings.read,
                  if (info.bookmarked) strings.bookmarked,
                ].join(' · '),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: Space.xs,
                  runSpacing: Space.xs,
                  children: [
                    if (info.wasRead) statusIcon(Icons.done_rounded),
                    if (info.bookmarked) statusIcon(Icons.bookmark_rounded),
                    if (!info.available && !mapped)
                      statusIcon(Icons.error_outline_rounded)
                    else if (info.available && (!mapped || selecting))
                      statusIcon(Icons.offline_pin_outlined),
                    if (unmatched) statusIcon(Icons.link_off_rounded),
                    if (details.isNotEmpty)
                      Text(details.join(' · '), style: statusStyle),
                  ],
                ),
              ),
        leading: leading(),
        trailing: selecting
            ? null
            : mapped
            ? IconButton(
                constraints: const BoxConstraints(
                  minWidth: Space.target,
                  minHeight: Space.target,
                ),
                tooltip: info.available
                    ? strings.deleteContent
                    : strings.download,
                icon: Icon(
                  info.available
                      ? Icons.download_done_rounded
                      : Icons.download_outlined,
                ),
                onPressed: transfer,
              )
            : null,
        onTap: selecting ? select : open,
        onLongPress: extend ?? select,
      ),
    );

    return SelectionShortcut(
      selected: selected,
      onSelect: select,
      builder: (row) => CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.enter,
            shift: true,
            includeRepeats: false,
          ): ?extend,
        },
        child: revealed
            ? Semantics(liveRegion: true, child: tile(row))
            : tile(row),
      ),
    );
  }
}
