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
}) async {
  final strings = context.l10n;
  final start = startIndex.clamp(0, rows.length);
  final remaining = rows.length - start;
  final picked = await sheet<_Transfer>(
    context,
    Builder(
      builder: (dialog) {
        Widget action(_Transfer choice, IconData icon, String label) =>
            ActionTile(
              icon: icon,
              title: label,
              onTap: () => Navigator.pop(dialog, choice),
            );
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
              if (remaining >= 1)
                action(
                  _Transfer.next1,
                  Icons.looks_one_outlined,
                  strings.downloadNextCount(1),
                ),
              if (remaining >= 2)
                action(
                  _Transfer.next5,
                  Icons.looks_5_outlined,
                  strings.downloadNextCount(5),
                ),
              if (remaining >= 6)
                action(
                  _Transfer.next10,
                  Icons.playlist_play_rounded,
                  strings.downloadNextCount(10),
                ),
              action(
                _Transfer.unread,
                Icons.mark_email_unread_outlined,
                strings.downloadUnread,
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
    );
  }
  return [
    for (final (i, row) in rows.indexed)
      if (picked == _Transfer.all || !row.wasRead) i,
  ];
}

Future<List<int>?> chooseChapterRange(
  BuildContext context,
  int total, {
  required bool next,
}) => showDialog<List<int>>(
  context: context,
  builder: (_) => _Range(total, next),
);

class _Range extends StatefulWidget {
  const _Range(this.total, this.next);
  final int total;
  final bool next;
  @override
  State<_Range> createState() => _RangeState();
}

class _RangeState extends State<_Range> {
  final _start = TextEditingController();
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
    final range = chapterRange(
      widget.total,
      _start.text,
      _end.text,
      next: widget.next,
    );
    Widget input(TextEditingController controller, String label) => TextField(
      controller: controller,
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
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: range.isEmpty ? null : () => Navigator.pop(context, range),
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
