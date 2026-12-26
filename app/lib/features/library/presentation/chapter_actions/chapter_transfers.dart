import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../domain/library.dart';
import 'chapter_view.dart';

enum _Transfer { all, unread, next1, next5, next10, range, next }

/// Returns up to [count] valid chapter indices starting at [startIndex].
List<int> nextChapterIndices(
  List<ChapterInfo> rows, {
  required int startIndex,
  required int count,
}) {
  if (rows.isEmpty || count <= 0) return const [];
  final start = startIndex.clamp(0, rows.length);
  final end = (start + count).clamp(start, rows.length);
  return [for (var i = start; i < end; i++) i];
}

Future<List<int>?> chapterDownloads(
  BuildContext context,
  List<ChapterInfo> rows, {
  int startIndex = 0,
  Set<int>? mapped,
}) async {
  final strings = context.l10n;
  final start = startIndex.clamp(0, rows.length);
  final remaining = rows.length - start;
  final eligible = mapped == null
      ? null
      : transferTargets(rows, mapped, mapped, remove: false);
  final unread = [
    for (final (i, row) in rows.indexed)
      if (!row.wasRead) i,
  ];
  final unreadCount = eligible == null
      ? unread.length
      : unread.where(eligible.contains).length;
  final picked = await sheet<_Transfer>(
    context,
    Builder(
      builder: (dialog) {
        Widget action(
          _Transfer choice,
          IconData icon,
          String label, {
          int? count,
          int? total,
        }) => ActionTile(
          icon: icon,
          title: label,
          subtitle: eligible != null && count != null && total != null
              ? strings.bookFlowEligible(count, total)
              : null,
          onTap: count == 0 ? null : () => Navigator.pop(dialog, choice),
        );
        Widget quick(_Transfer choice, IconData icon, int size) {
          final range = nextChapterIndices(rows, startIndex: start, count: size);
          return action(
            choice,
            icon,
            strings.downloadNextCount(range.length),
            count: eligible == null ? null : range.where(eligible.contains).length,
            total: range.length,
          );
        }
        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                strings.downloadChapters,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: Space.sm),
              if (eligible != null)
                Text(
                  strings.bookFlowDownloadHint,
                  style: Theme.of(dialog).textTheme.bodyMedium,
                ),
              if (remaining >= 1)
                quick(_Transfer.next1, Icons.looks_one_outlined, 1),
              if (remaining >= 2)
                quick(_Transfer.next5, Icons.looks_5_outlined, 5),
              if (remaining >= 6)
                quick(_Transfer.next10, Icons.playlist_play_rounded, 10),
              action(
                _Transfer.unread,
                Icons.mark_email_unread_outlined,
                strings.downloadUnread,
                count: unreadCount,
                total: unread.length,
              ),
              action(
                _Transfer.range,
                Icons.linear_scale,
                strings.downloadChapterRange,
              ),
              action(
                _Transfer.next,
                Icons.skip_next_outlined,
                strings.downloadNextChapters,
              ),
              action(
                _Transfer.all,
                Icons.download_rounded,
                strings.downloadAll,
                count: eligible?.length,
                total: rows.length,
              ),
            ],
          ),
        );
      },
    ),
  );
  if (!context.mounted || picked == null) return null;
  if (picked == _Transfer.next1) {
    return nextChapterIndices(rows, startIndex: start, count: 1);
  }
  if (picked == _Transfer.next5) {
    return nextChapterIndices(rows, startIndex: start, count: 5);
  }
  if (picked == _Transfer.next10) {
    return nextChapterIndices(rows, startIndex: start, count: 10);
  }
  if (picked == _Transfer.next || picked == _Transfer.range) {
    return chooseChapterRange(
      context,
      rows.length,
      next: picked == _Transfer.next,
      startIndex: picked == _Transfer.next && remaining > 0 ? start : null,
      eligible: eligible,
    );
  }
  if (picked == _Transfer.unread) return unread;
  return List.generate(rows.length, (i) => i, growable: false);
}

Future<List<int>?> chooseChapterRange(
  BuildContext context,
  int total, {
  required bool next,
  int? startIndex,
  Set<int>? eligible,
}) => showDialog<List<int>>(
  context: context,
  builder: (_) => _Range(total, next, startIndex, eligible),
);

class _Range extends StatefulWidget {
  const _Range(this.total, this.next, this.startIndex, this.eligible);
  final int total;
  final bool next;
  final int? startIndex;
  final Set<int>? eligible;
  @override
  State<_Range> createState() => _RangeState();
}

class _RangeState extends State<_Range> {
  late final _start = TextEditingController(
    text: widget.startIndex == null ? '' : (widget.startIndex! + 1).toString(),
  );
  late final _end = TextEditingController(text: widget.next ? '10' : '');
  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    List<int> currentRange() => chapterRange(
      widget.total,
      _start.text,
      _end.text,
      next: widget.next,
    );
    final range = currentRange();
    final eligible = widget.eligible;
    final count = eligible == null
        ? range.length
        : range.where(eligible.contains).length;

    void submit() {
      final selection = currentRange();
      if (selection.isEmpty ||
          eligible != null && !selection.any(eligible.contains)) {
        return;
      }
      Navigator.pop(context, selection);
    }

    Widget input(TextEditingController controller, String label) => TextField(
      controller: controller,
      autofocus: widget.startIndex == null
          ? controller == _start
          : controller == _end,
      onSubmitted: controller == _end ? (_) => submit() : null,
      keyboardType: TextInputType.number,
      textInputAction: controller == _start
          ? TextInputAction.next
          : TextInputAction.done,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) => setState(() {}),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(
        widget.next
            ? strings.downloadNextChapters
            : strings.downloadChapterRange,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(strings.transferRange(widget.total)),
          const SizedBox(height: Space.lg),
          input(_start, strings.startChapter),
          const SizedBox(height: Space.lg),
          input(
            _end,
            widget.next ? strings.numberOfChapters : strings.endChapter,
          ),
          if (range.isNotEmpty) ...[
            const SizedBox(height: Space.md),
            Semantics(
              liveRegion: true,
              child: Text(
                strings.bookOrdinal(
                  range.length == 1
                      ? strings.formatNumber(range.first + 1)
                      : '\u2066${strings.formatNumber(range.first + 1)}'
                          '–${strings.formatNumber(range.last + 1)}\u2069',
                ),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (eligible != null)
              Semantics(
                liveRegion: true,
                child: Text(strings.bookFlowEligible(count, range.length)),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: count == 0 ? null : submit,
          child: Text(strings.download),
        ),
      ],
    );
  }
}

Future<bool> confirmRemoval(BuildContext context, int count) {
  final strings = context.l10n;
  return confirmReaderAction(
    context,
    strings.deleteContent,
    strings.transferRetain(count),
  );
}
