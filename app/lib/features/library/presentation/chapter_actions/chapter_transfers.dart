import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../domain/library.dart';
import 'chapter_view.dart';

enum _Transfer { all, unread, next1, next5, next10, range, next }

// A review threshold only. The queue owns capacity and admission.
const largeChapterDownload = 100;

Future<bool> reviewLargeChapterDownload(
  BuildContext context,
  String title,
  String scope,
) {
  final s = context.l10n;
  return confirmReaderAction(
    context,
    title,
    '$scope\n\n${s.bookFlowLargeDownload}',
    action: s.download,
  );
}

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
  bool downloadAll = false,
  int startIndex = 0,
  Set<int>? mapped,
  Set<int>? pending,
  bool Function()? stillCurrent,
}) async {
  final strings = context.l10n;
  final start = startIndex.clamp(0, rows.length);
  final remaining = rows.length - start;
  final eligible = mapped == null
      ? null
      : transferTargets(rows, mapped, mapped, remove: false);
  if (pending != null) eligible?.removeAll(pending);
  var unreadTotal = 0;
  var unreadCount = 0;
  if (!downloadAll) {
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].wasRead) continue;
      unreadTotal++;
      if (eligible == null || eligible.contains(i)) unreadCount++;
    }
  }
  // The book menu already picked the scope. It still needs the same review.
  final picked = downloadAll
      ? _Transfer.all
      : await sheet<_Transfer>(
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
                onTap: count == 0
                    ? null
                    : () {
                        if (ModalRoute.of(dialog)?.isCurrent == true) {
                          Navigator.pop(dialog, choice);
                        }
                      },
              );
              Widget quick(_Transfer choice, IconData icon, int size) {
                final range = nextChapterIndices(
                  rows,
                  startIndex: start,
                  count: size,
                );
                return action(
                  choice,
                  icon,
                  strings.downloadNextCount(range.length),
                  count: eligible == null
                      ? null
                      : range.where(eligible.contains).length,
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
                    Text(strings.bookFlowTransferScope),
                    if (eligible != null)
                      Text(
                        pending == null
                            ? strings.bookFlowDownloadHint
                            : strings.downloadEligibleHint,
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
                      total: unreadTotal,
                    ),
                    action(
                      _Transfer.range,
                      Icons.linear_scale,
                      strings.downloadChapterRange,
                      count: eligible?.length ?? rows.length,
                    ),
                    action(
                      _Transfer.next,
                      Icons.skip_next_outlined,
                      strings.downloadNextChapters,
                      count: eligible?.length ?? rows.length,
                    ),
                    action(
                      _Transfer.all,
                      Icons.download_rounded,
                      strings.downloadAll,
                      count: eligible?.length ?? rows.length,
                      total: rows.length,
                    ),
                  ],
                ),
              );
            },
          ),
        );
  if (!context.mounted || picked == null || stillCurrent?.call() == false) {
    return null;
  }
  if (picked == _Transfer.next || picked == _Transfer.range) {
    final chosen = await chooseChapterRange(
      context,
      rows.length,
      next: picked == _Transfer.next,
      startIndex: picked == _Transfer.next && remaining > 0 ? start : null,
      eligible: eligible,
    );
    if (chosen == null || !context.mounted || stillCurrent?.call() == false) {
      return null;
    }
    return chosen;
  }
  if (picked == _Transfer.all || picked == _Transfer.unread) {
    final unread = picked == _Transfer.unread;
    final total = unread ? unreadTotal : rows.length;
    final count = unread ? unreadCount : (eligible?.length ?? total);
    if (count >= largeChapterDownload) {
      final approved = await reviewLargeChapterDownload(
        context,
        unread ? strings.downloadUnread : strings.downloadAll,
        '${strings.bookFlowEligible(count, total)}\n\n${strings.bookFlowTransferScope}',
      );
      if (!approved || !context.mounted || stillCurrent?.call() == false) {
        return null;
      }
    }
    // Keep source order even for sparse or reordered provider mappings.
    return [
      for (var i = 0; i < rows.length; i++)
        if ((!unread || !rows[i].wasRead) &&
            (eligible == null || eligible.contains(i)))
          i,
    ];
  }
  final indices = switch (picked) {
    _Transfer.next1 => nextChapterIndices(rows, startIndex: start, count: 1),
    _Transfer.next5 => nextChapterIndices(rows, startIndex: start, count: 5),
    _Transfer.next10 => nextChapterIndices(rows, startIndex: start, count: 10),
    _ => const <int>[],
  };
  return _selected(indices, eligible);
}

List<int> _selected(List<int> range, Set<int>? eligible) => eligible == null
    ? range
    : range.where(eligible.contains).toList(growable: false);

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
  late String _from, _to;
  late List<int> _range;
  late int _count;

  @override
  void initState() {
    super.initState();
    _preview();
  }

  void _preview() {
    _from = _start.text;
    _to = _end.text;
    // Clearing the quantity while editing must not select the rest of the book.
    _range = _to.trim().isEmpty
        ? const []
        : chapterRange(widget.total, _from, _to, next: widget.next);
    final eligible = widget.eligible;
    _count = eligible == null
        ? _range.length
        : eligible.length < _range.length
        ? eligible.where(_range.contains).length
        : _range.where(eligible.contains).length;
  }

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final range = _range;
    final eligible = widget.eligible;
    final count = _count;

    void submit() {
      if (count == 0 ||
          !identical(range, _range) ||
          _start.text != _from ||
          _end.text != _to ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      Navigator.pop(context, _selected(range, eligible));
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
      onChanged: (_) => setState(_preview),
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
            if (count >= largeChapterDownload)
              Text(strings.bookFlowLargeDownload),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (ModalRoute.of(context)?.isCurrent == true) {
              Navigator.pop(context);
            }
          },
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: count == 0 ? null : submit,
          child: Text(
            count >= largeChapterDownload
                ? strings.catalogDownload(count)
                : strings.download,
          ),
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
