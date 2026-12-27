import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' show confirmReaderAction;
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/shared/domain/numbers.dart' show positiveInteger;

import '../../domain/library.dart';

Future<bool> confirmChapterReveal(
  BuildContext context, {
  required bool unread,
  required bool clearSearch,
  required bool clearFilters,
}) {
  final s = context.l10n;
  return confirmReaderAction(
    context,
    unread ? s.bookJumpFirstUnread : s.findCurrentChapter,
    unread ? s.bookFlowUnreadHidden : s.bookCurrentChapterHidden,
    action: clearFilters
        ? clearSearch
              ? s.bookFlowClearChapterScope
              : s.clearFilters
        : s.clearSearch,
  );
}

/// Input uses original ordinals. Return positions in the caller's frozen view
/// so reverse order, custom sorts and gaps all follow the displayed rows.
Future<({int from, int to})?> chooseChapterPosition(
  BuildContext context, {
  required List<ChapterInfo> rows,
  required List<int> visible,
  int? extendFrom,
}) {
  final range = extendFrom != null;
  // Resolve only the edited endpoint. The visible order is frozen for the
  // lifetime of this dialog, including keyboard submission before a rebuild.
  ({String text, int slot, bool hidden}) resolve(String text) {
    final ordinal = positiveInteger(text);
    if (ordinal == null || ordinal > rows.length) {
      return (text: text, slot: -1, hidden: false);
    }
    final slot = visible.indexOf(ordinal - 1);
    return (text: text, slot: slot, hidden: slot < 0);
  }

  var start = resolve(range ? (extendFrom + 1).toString() : '');
  var end = resolve('');
  return showDialog<({int from, int to})>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        final title = range ? s.bookFlowSelectRange : s.bookFlowJump;
        final from = start.slot;
        final to = range ? end.slot : from;
        final valid = from >= 0 && to >= 0;
        void submit() {
          final first = start.slot;
          final last = range ? end.slot : first;
          if (first >= 0 &&
              last >= 0 &&
              ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context, (from: first, to: last));
          }
        }

        Widget field({required bool first}) {
          final last = !range || !first;
          final input = first ? start : end;
          final slot = input.slot;
          return TextFormField(
            initialValue: input.text,
            autofocus: last,
            keyboardType: TextInputType.number,
            textInputAction: last ? TextInputAction.done : TextInputAction.next,
            onChanged: (text) => update(() {
              if (first) {
                start = resolve(text);
              } else {
                end = resolve(text);
              }
            }),
            onFieldSubmitted: last ? (_) => submit() : null,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: !range
                  ? s.bookFlowOriginalNumber
                  : first
                  ? s.startChapter
                  : s.endChapter,
              helperText: slot < 0 ? null : rows[visible[slot]].title,
              helperMaxLines: 2,
              errorText: input.text.trim().isEmpty || slot >= 0
                  ? null
                  : input.hidden
                  ? s.bookFlowHiddenChapter
                  : s.transferRange(rows.length),
              errorMaxLines: 4,
            ),
          );
        }

        return AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s.transferRange(rows.length)),
              if (range) Text(s.bookFlowRangeHint),
              const SizedBox(height: Space.lg),
              field(first: true),
              if (range) ...[
                const SizedBox(height: Space.lg),
                field(first: false),
              ],
              const SizedBox(height: Space.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  range && valid
                      ? s.bookFlowRangeCount(
                          (to - from).abs() + 1,
                          visible.length,
                        )
                      : s.bookFlowVisibleCount(visible.length, rows.length),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.pop(context);
                }
              },
              child: Text(s.cancel),
            ),
            FilledButton(onPressed: valid ? submit : null, child: Text(title)),
          ],
        );
      },
    ),
  );
}
