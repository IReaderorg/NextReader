import 'dart:math';

import 'package:characters/characters.dart';

typedef WordEmphasis = ({int start, int end, bool strong});

final _word = RegExp(r'\S+');
final _ascii = RegExp(r'^[\x21-\x7e]+$');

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
    final source = match[0]!;
    final int prefix;
    if (_ascii.hasMatch(source)) {
      prefix = source.length ~/ 2 + 1;
    } else {
      final chars = source.characters;
      prefix = chars.take(chars.length ~/ 2 + 1).string.length;
    }
    final middle = a + prefix;
    add(a, middle, true);
    add(middle, b, false);
    if (result.length > 8192) return const [];
  }
  return result;
}
