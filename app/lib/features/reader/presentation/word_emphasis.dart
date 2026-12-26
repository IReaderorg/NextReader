import 'dart:math';

import 'package:characters/characters.dart';

typedef WordEmphasis = ({int start, int end, bool strong});

// Directional formatting marks and zero-width spaces have no visible
// weight. Keep joiners inside words for connected scripts and emoji.
final _word = RegExp(
  r'[^\s\u061c\u200b\u200e\u200f\u202a-\u202e\u2066-\u2069]+',
);

int _prefixLength(String text, int start, int end) {
  // Avoid allocating a substring and running a second regular expression
  // for every ASCII word in each pagination measurement.
  for (var i = start; i < end; i++) {
    if (text.codeUnitAt(i) > 0x7f) {
      final chars = text.substring(start, end).characters;
      return chars.take(chars.length ~/ 2 + 1).string.length;
    }
  }
  return (end - start) ~/ 2 + 1;
}

/// IReader uses the first half of a word, including the midpoint. Count
/// whole grapheme clusters so weights never split a combining mark or emoji.
/// Returned ranges are relative to the window, even across a page break.
List<WordEmphasis> wordEmphasis(String text, {int start = 0, int? end}) {
  final stop = end ?? text.length;
  RangeError.checkValidRange(start, stop, text.length);
  // Bound allocations on a scroll surface. Paginated layout calls this on
  // individual visible pages and short measurement chunks.
  const maxUnits = 65536;
  const maxWord = 256;
  if (stop - start > maxUnits || start == stop) return const [];
  final from = max(0, start - maxWord);
  final around = text.substring(from, min(text.length, stop + maxWord));
  final result = <WordEmphasis>[];
  void add(int a, int b, bool strong) {
    final left = max(a, start);
    final right = min(b, stop);
    if (left < right) {
      result.add((start: left - start, end: right - start, strong: strong));
    }
  }

  for (final match in _word.allMatches(around)) {
    final a = from + match.start;
    final b = from + match.end;
    if (a >= stop) break;
    if (b <= start || b - a > maxWord) continue;
    final middle = a + _prefixLength(text, a, b);
    add(a, middle, true);
    add(middle, b, false);
    if (result.length > 8192) return const [];
  }
  return result;
}
