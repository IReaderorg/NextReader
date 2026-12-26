import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/shared/domain/numbers.dart' show positiveInteger;

import '../../domain/library.dart';

/// Input uses original ordinals. Return positions in the caller's frozen view
/// so reverse order, custom sorts and gaps all follow the displayed rows.
Future<({int from, int to})?> chooseChapterPosition(
  BuildContext context, {
  required List<ChapterInfo> rows,
  required List<int> visible,
  int? extendFrom,
}) {
  final range = extendFrom != null;
  var start = range ? (extendFrom + 1).toString() : '';
  var end = '';
  return showDialog<({int from, int to})>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final s = context.l10n;
        final title = range ? s.bookFlowSelectRange : s.bookFlowJump;
        int position(String value) {
          final ordinal = positiveInteger(value);
          if (ordinal == null || ordinal > rows.length) return -1;
          return visible.indexOf(ordinal - 1);
        }

        final from = position(start);
        final to = range ? position(end) : from;
        final valid = from >= 0 && to >= 0;
        void submit() {
          final first = position(start);
          final last = range ? position(end) : first;
          if (first >= 0 && last >= 0 && ModalRoute.isCurrentOf(context) == true) {
            Navigator.pop(context, (from: first, to: last));
          }
        }

        Widget field(String value, int slot, {required bool first}) {
          final last = !range || !first;
          final ordinal = positiveInteger(value);
          final hidden = ordinal != null && ordinal <= rows.length && slot < 0;
          return TextFormField(
            initialValue: value,
            autofocus: last,
            keyboardType: TextInputType.number,
            textInputAction: last ? TextInputAction.done : TextInputAction.next,
            onChanged: (text) => update(() {
              if (first) {
                start = text;
              } else {
                end = text;
              }
            }),
            onFieldSubmitted: last ? (_) => submit() : null,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: !range
                  ? s.bookFlowOriginalNumber
                  : first ? s.startChapter : s.endChapter,
              helperText: slot < 0 ? null : rows[visible[slot]].title,
              helperMaxLines: 2,
              errorText: value.trim().isEmpty || slot >= 0
                  ? null
                  : hidden ? s.bookFlowHiddenChapter : s.transferRange(rows.length),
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
              field(start, from, first: true),
              if (range) ...[
                const SizedBox(height: Space.lg),
                field(end, to, first: false),
              ],
              const SizedBox(height: Space.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  range && valid
                      ? s.bookFlowRangeCount((to - from).abs() + 1, visible.length)
                      : s.bookFlowVisibleCount(visible.length, rows.length),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.cancel),
            ),
            FilledButton(onPressed: valid ? submit : null, child: Text(title)),
          ],
        );
      },
    ),
  );
}
