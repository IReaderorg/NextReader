import 'dart:collection';

import 'package:material_ui/material_ui.dart';

import '../../../../design/chapter_body.dart';
import '../../../../l10n/app_strings.dart';
import '../../../library/domain/notebook.dart';

/// A chapter bookmark has no text range. Other targets are rechecked against
/// their original quote or literal search before scrolling the page.
final class NotebookTarget {
  const NotebookTarget._(
    this.bookId,
    this.index,
    this.start,
    this.end,
    this._match,
    this._isSearch, {
    this.isBookmark = false,
    this.title,
  });
  factory NotebookTarget.bookmark(int bookId, int index, {String? title}) =>
      NotebookTarget._(
        bookId,
        index,
        0,
        0,
        '',
        false,
        isBookmark: true,
        title: title,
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
      NotebookTarget._(
        bookId,
        hit.index,
        hit.start,
        hit.end,
        query,
        true,
        title: hit.title,
      );
  final int bookId;
  final int index;
  final String? title;
  final int start;
  final int end;
  final String _match;
  final bool _isSearch;
  final bool isBookmark;

  TextRange? resolve(String text, {required int bookId, required int index}) {
    if (isBookmark ||
        this.bookId != bookId ||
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

typedef _Mark = ({int id, int start, int end, int color, double updatedAt});

/// Keep only the geometry and ordering needed to paint this chapter. The
/// (potentially large) note and quote strings belong to the editor.
class ChapterHighlights {
  final _marks = <_Mark>[];
  List<TextSpan>? _base;
  ColorScheme? _scheme;
  String? _text;
  bool _photo = false;

  bool get isEmpty => _marks.isEmpty;

  void add(Iterable<Note> notes) {
    for (final note in notes) {
      _marks.add((
        id: note.id,
        start: note.start,
        end: note.end,
        color: note.color,
        updatedAt: note.updatedAt,
      ));
    }
    _base = null;
  }

  void addAnchors(
    String text,
    Iterable<HighlightAnchor> anchors, {
    String? original,
    PreparedOffsets? highlightOffsets,
  }) {
    if ((original == null) != (highlightOffsets == null)) return;
    final source = original ?? text;
    for (final row in anchors) {
      // Only the preparation that produced this text can identify a range.
      // A repeated quote elsewhere is never a substitute for a missing map.
      final start = highlightOffsets == null
          ? row.start
          : highlightOffsets[(row.start, row.end)];
      final quote = row.quote;
      if (start == null ||
          quote == null ||
          quote.isEmpty ||
          row.color < 0 ||
          row.color >= HighlightColor.values.length ||
          !row.updatedAt.isFinite ||
          row.end - row.start != quote.length ||
          !validRange(source, row.start, row.end) ||
          !source.startsWith(quote, row.start)) {
        continue;
      }
      final end = start + quote.length;
      if (highlightOffsets != null &&
          (!validRange(text, start, end) || !text.startsWith(quote, start))) {
        continue;
      }
      _marks.add((
        id: row.id,
        start: start,
        end: end,
        color: row.color,
        updatedAt: row.updatedAt,
      ));
    }
    _base = null;
  }

  /// The latest edit wins an overlap. Compute that order once for a given
  /// palette. Narration only changes the spans touching its current range.
  List<TextSpan> spans(
    String text,
    TextRange? focus,
    ColorScheme colors, {
    bool overPhoto = false,
  }) {
    if (_scheme != colors || _photo != overPhoto || !identical(_text, text)) {
      _scheme = colors;
      _photo = overPhoto;
      _text = text;
      _base = null;
    }
    final base = _base ??= _layout(text, colors, overPhoto);
    if (focus == null) return base;
    final from = focus.start.clamp(0, text.length);
    final to = focus.end.clamp(0, text.length);
    if (from >= to) return base;
    final result = <TextSpan>[];
    var start = 0;
    for (final span in base) {
      final piece = span.text!;
      final end = start + piece.length;
      if (end <= from || start >= to) {
        result.add(span);
      } else {
        if (start < from) {
          result.add(
            TextSpan(text: piece.substring(0, from - start), style: span.style),
          );
        }
        // A focus can cover many notes. Paint it once, retaining the
        // original note runs in the base for when the focus moves on.
        if (start <= from) {
          result.add(
            TextSpan(text: text.substring(from, to), style: focusStyle(colors)),
          );
        }
        if (end > to) {
          result.add(
            TextSpan(text: piece.substring(to - start), style: span.style),
          );
        }
      }
      start = end;
    }
    return result;
  }

  static TextStyle focusStyle(ColorScheme colors) =>
      TextStyle(color: colors.onPrimary, backgroundColor: colors.primary);

  List<TextSpan> _layout(String text, ColorScheme colors, bool overPhoto) {
    final changes = SplayTreeMap<int, List<_Mark>>();
    for (final mark in _marks) {
      (changes[mark.start] ??= []).add(mark);
      (changes[mark.end] ??= []).add(mark);
    }
    changes[text.length] ??= [];
    final active = SplayTreeSet<_Mark>((a, b) {
      final order = a.updatedAt.compareTo(b.updatedAt);
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
    final paints = <int, TextStyle>{};
    final result = <TextSpan>[];
    var start = 0;
    int? previous;
    for (final entry in changes.entries) {
      final end = entry.key;
      for (final mark in entry.value) {
        if (mark.start == end) {
          active.add(mark);
        } else {
          active.remove(mark);
        }
      }
      // Ignore boundaries hidden under a newer highlight or between
      // consecutive notes of the same color. Their anchors stay separate.
      final next = active.isEmpty ? null : active.last.color;
      if (next == previous && end != text.length) continue;
      if (end > start) {
        TextStyle? style;
        final color = previous;
        if (color != null) {
          style = paints.putIfAbsent(color, () {
            final tint = HighlightColor.values[color].color.withValues(
              alpha: colors.brightness == Brightness.dark ? .35 : .4,
            );
            return overPhoto
                ? ReaderPaper.photoHighlight(tint, colors)
                : TextStyle(backgroundColor: tint);
          });
        }
        result.add(TextSpan(text: text.substring(start, end), style: style));
      }
      previous = next;
      start = end;
    }
    return result;
  }
}

List<TextSpan> highlightedSpans(
  String text,
  List<Note> marks,
  TextRange? focus,
  ColorScheme colors, {
  bool overPhoto = false,
}) => (ChapterHighlights()..add(marks)).spans(
  text,
  focus,
  colors,
  overPhoto: overPhoto,
);
