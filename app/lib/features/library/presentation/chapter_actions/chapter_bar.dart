import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../domain/library.dart';
import '../selection_shortcut.dart';

enum ChapterAction {
  read,
  unread,
  previous,
  bookmark,
  unbookmark,
  download,
  translate,
  remove,
}

AppBar chapterSelectionBar(
  BuildContext context, {
  required int count,
  required bool busy,
  bool loading = false,
  required VoidCallback close,
  required VoidCallback selectAll,
  required VoidCallback invert,
  required VoidCallback between,
}) {
  final strings = context.l10n;
  final canSelect = !busy && !loading;
  return AppBar(
    leading: IconButton(
      tooltip: strings.deselectAll,
      icon: const Icon(Icons.close_rounded),
      onPressed: busy ? null : close,
    ),
    title: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(strings.formatNumber(count)),
    ),
    actions: [
      IconButton(
        tooltip: strings.selectAll,
        icon: const Icon(Icons.select_all_rounded),
        onPressed: canSelect ? selectAll : null,
      ),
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
  );
}

class ChapterActionBar extends StatelessWidget {
  const ChapterActionBar({
    super.key,
    required this.rows,
    required this.selected,
    required this.mapped,
    required this.onAction,
  });
  final List<ChapterInfo> rows;
  final Set<int> selected;
  final Set<int> mapped;
  final ValueChanged<ChapterAction>? onAction;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    Widget action(ChapterAction item, IconData icon, String tooltip) =>
        IconButton(
          tooltip: tooltip,
          icon: Icon(icon),
          onPressed: onAction == null ? null : () => onAction!(item),
        );
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.xs),
          child: Wrap(
            alignment: WrapAlignment.spaceEvenly,
            children: [
              if (selected.any((i) => mapped.contains(i) && !rows[i].available))
                action(
                  ChapterAction.download,
                  Icons.download_outlined,
                  strings.download,
                ),
              if (selected.any((i) => !rows[i].bookmarked))
                action(
                  ChapterAction.bookmark,
                  Icons.bookmark_add_outlined,
                  strings.bookmark,
                ),
              if (selected.any((i) => rows[i].bookmarked))
                action(
                  ChapterAction.unbookmark,
                  Icons.bookmark_remove_outlined,
                  strings.readerRemoveBookmark,
                ),
              if (selected.any((i) => !rows[i].wasRead))
                action(
                  ChapterAction.read,
                  Icons.done_rounded,
                  strings.markAsRead,
                ),
              if (selected.any((i) => rows[i].wasRead))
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
              if (selected.any((i) => rows[i].available))
                action(
                  ChapterAction.translate,
                  Icons.translate_rounded,
                  strings.translate,
                ),
              if (selected.any((i) => mapped.contains(i) && rows[i].available))
                action(
                  ChapterAction.remove,
                  Icons.delete_outline_rounded,
                  strings.deleteContent,
                ),
            ],
          ),
        ),
      ),
    );
  }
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
    this.highlight,
    this.matchNumber = false,
    this.showUpload = false,
    this.extend,
    required this.open,
    required this.select,
    required this.transfer,
  });
  final int index;
  final ChapterInfo info;
  final bool current, mapped, selected, selecting, numbersOnly;
  final VoidCallback? open, select, transfer, extend;
  final RegExp? highlight;
  final bool matchNumber, showUpload;

  Widget _label(BuildContext context, String label, bool activeCurrent) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = activeCurrent
        ? theme.textTheme.bodyLarge?.copyWith(
            color: colors.primary,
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
    // The status text also names the decorative bookmark and offline icons.
    final upload = info.uploadedAtMs;
    final status = [
      if (showUpload &&
          upload != null &&
          upload > 0 &&
          upload <= 253402300799999)
        MaterialLocalizations.of(context)
            .formatCompactDate(DateTime.fromMillisecondsSinceEpoch(upload)),
      if (info.bookmarked) strings.bookmarked,
      if (info.wasRead) strings.read,
      if (info.available)
        strings.offline
      else if (mapped)
        strings.online
      else
        strings.noChapters,
    ];
    final label = numbersOnly && (highlight == null || matchNumber)
        ? '${strings.chapter} $number'
        : info.title;
    final activeCurrent = !selecting && current;

    Widget tile(FocusNode row) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: ListTile(
        focusNode: row,
        contentPadding: const EdgeInsetsDirectional.fromSTEB(10, 2, 4, 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        tileColor: activeCurrent
            ? colors.primaryContainer.withValues(alpha: .42)
            : null,
        selected: selecting ? selected : current,
        selectedTileColor: selecting
            ? colors.secondaryContainer
            : colors.primaryContainer.withValues(alpha: .42),
        selectedColor: selecting ? colors.onSecondaryContainer : colors.primary,
        title: _label(context, label, activeCurrent),
        subtitle: Row(
          children: [
            if (info.available) ...[
              Icon(Icons.check_circle_rounded, size: 14, color: colors.primary),
              const SizedBox(width: 5),
            ],
            Expanded(
              child: Text(
                status.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        leading: selecting && selected
            ? const Icon(Icons.check_circle_rounded)
            : activeCurrent
            ? Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: colors.primary,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.menu_book_rounded,
                  size: 20,
                  color: colors.onPrimary,
                ),
              )
            : selecting
            ? const Icon(Icons.circle_outlined)
            : numbersOnly
            ? null
            : ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 44),
                child: FittedBox(fit: BoxFit.scaleDown, child: Text(number)),
              ),
        trailing: selecting
            ? null
            : mapped
            ? IconButton(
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
            : info.bookmarked
            ? Icon(Icons.bookmark_rounded, color: colors.primary)
            : null,
        onTap: selecting ? select : open,
        onLongPress: extend ?? select,
      ),
    );

    return SelectionShortcut(
      selected: selected,
      onSelect: select,
      builder: tile,
    );
  }
}
