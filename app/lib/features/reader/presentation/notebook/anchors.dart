import 'dart:collection';

import 'package:material_ui/material_ui.dart';

import '../../../../design/chapter_body.dart';
import '../../../../l10n/app_strings.dart';
import '../../../library/domain/notebook.dart';

/// A target has meaning only in the exact source chapter and is rechecked
/// against its original quote or literal search before it can scroll the page.
final class NotebookTarget {
  const NotebookTarget._(
    this.bookId,
    this.index,
    this.start,
    this.end,
    this._match,
    this._isSearch,
  );
  factory NotebookTarget.note(Note note) => NotebookTarget._(
    note.bookId,
    note.index,
    note.start,
    note.end,
    note.status == null ? note.quote : '',
    false,
  );
  factory NotebookTarget.search(int bookId, TextHit hit, String query) =>
      NotebookTarget._(bookId, hit.index, hit.start, hit.end, query, true);
  final int bookId;
  final int index;
  final int start;
  final int end;
  final String _match;
  final bool _isSearch;

  TextRange? resolve(String text, {required int bookId, required int index}) {
    if (this.bookId != bookId ||
        this.index != index ||
        _match.isEmpty ||
        !validRange(text, start, end)) {
      return null;
    }
    if (_isSearch) {
      final pattern = RegExp(
        RegExp.escape(_match),
        caseSensitive: false,
        unicode: true,
      );
      if (pattern.matchAsPrefix(text, start)?.end != end) return null;
    } else if (_match.length != end - start ||
        !text.startsWith(_match, start)) {
      return null;
    }
    return TextRange(start: start, end: end);
  }
}

bool validRange(String text, int start, int end) {
  if (start < 0 || end <= start || end > text.length) return false;
  // CharacterRange expands a split grapheme to its full UTF-16 boundaries.
  // Reject that expansion instead of silently coloring a different passage.
  final full = CharacterRange.at(text, start, end);
  return full.stringBeforeLength == start &&
      full.stringAfterLength == text.length - end;
}

/// The persisted palette uses these indices. Append new colors at the end.
enum HighlightColor {
  yellow(Color(0xFFFFC107)),
  green(Color(0xFF4CAF50)),
  blue(Color(0xFF2196F3)),
  pink(Color(0xFFEC407A)),
  purple(Color(0xFFAB47BC)),
  orange(Color(0xFFFF7043));

  const HighlightColor(this.color);
  final Color color;
  String label(AppStrings labels) => switch (this) {
    HighlightColor.yellow => labels.noteYellow,
    HighlightColor.green => labels.noteGreen,
    HighlightColor.blue => labels.noteBlue,
    HighlightColor.pink => labels.notePink,
    HighlightColor.purple => labels.notePurple,
    HighlightColor.orange => labels.noteOrange,
  };
}

List<Note> validHighlights(
  String text,
  Iterable<Note> notes, {
  required int bookId,
  required int index,
}) => [
  for (final note in notes)
    if (note.color >= 0 &&
        note.color < HighlightColor.values.length &&
        NotebookTarget.note(note).resolve(text, bookId: bookId, index: index) !=
            null)
      note,
];

/// Split only at start/end events. When highlights overlap, the latest edit
/// wins. Search focus temporarily takes priority and leaves the text intact.
List<TextSpan> highlightedSpans(
  String text,
  List<Note> marks,
  TextRange? focus,
  ColorScheme colors, {
  bool overPhoto = false,
}) {
  final changes = SplayTreeMap<int, List<Note>>();
  void at(int offset, Note? note) {
    final events = changes.putIfAbsent(offset, () => []);
    if (note != null) events.add(note);
  }

  for (final note in marks) {
    at(note.start, note);
    at(note.end, note);
  }
  if (focus != null) {
    at(focus.start, null);
    at(focus.end, null);
  }
  at(text.length, null);
  final active = SplayTreeSet<Note>((a, b) {
    final order = a.updatedAt.compareTo(b.updatedAt);
    return order == 0 ? a.id.compareTo(b.id) : order;
  });
  final result = <TextSpan>[];
  var start = 0;
  for (final entry in changes.entries) {
    final end = entry.key;
    if (end > start) {
      TextStyle? style;
      if (focus != null && start >= focus.start && end <= focus.end) {
        style = TextStyle(
          color: colors.onPrimary,
          backgroundColor: colors.primary,
        );
      } else if (active.isNotEmpty) {
        final tint = HighlightColor.values[active.last.color].color.withValues(
          alpha: colors.brightness == Brightness.dark ? .35 : .4,
        );
        style = overPhoto
            ? ReaderPaper.photoHighlight(tint, colors)
            : TextStyle(backgroundColor: tint);
      }
      result.add(TextSpan(text: text.substring(start, end), style: style));
    }
    for (final note in entry.value) {
      if (note.start == end) {
        active.add(note);
      } else {
        active.remove(note);
      }
    }
    start = end;
  }
  return result;
}
