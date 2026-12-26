import 'package:characters/characters.dart';

import '../domain/passage.dart';

/// Lazy partitions of an immutable UTF-16 chapter. The split before each fixed
/// stride depends only on its own short look-behind, so skipping to the final
/// paragraph never shapes or copies any preceding page.
final class TextWindows {
  TextWindows(this.text, {this.step = stride}) : assert(step >= 32);
  final int step;
  final String text;
  static const stride = 3072;
  static const maximum = stride + stride ~/ 4;
  int get count => (text.length + step - 1) ~/ step;

  // The highlight cursor uses much smaller strides than the viewport.
  // Cache only nearby boundaries, even after a seek to the final passage.
  static const _cutCapacity = 16;
  final _cuts = <int, int>{};

  /// Follow long, unwrapped paragraphs without changing skip behavior.
  SpokenRange? focus(int offset, SpokenRange? target) {
    if (target == null || target.end - target.start <= 768) return target;
    // Platform offsets can land in a paragraph's trimmed leading/trailing
    // whitespace. Always intersect a window that overlaps the spoken text.
    final visible = range(indexOf(offset.clamp(target.start, target.end - 1)));
    return (
      start: target.start > visible.start ? target.start : visible.start,
      end: target.end < visible.end ? target.end : visible.end,
    );
  }

  int indexOf(int offset) {
    if (text.isEmpty || offset <= 0) return 0;
    if (offset >= text.length) return count - 1;
    final coarse = offset ~/ step;
    return offset >= _cut(coarse + 1) ? coarse + 1 : coarse;
  }

  SpokenRange range(int index) {
    RangeError.checkValidIndex(index, text, 'index', count);
    return (start: _cut(index), end: _cut(index + 1));
  }

  int _cut(int index) {
    if (index == 0) return 0;
    if (index == count) return text.length;
    final cached = _cuts[index];
    if (cached != null) return cached;
    if (_cuts.length >= _cutCapacity) _cuts.remove(_cuts.keys.first);
    return _cuts[index] = _split(index * step);
  }

  int _split(int edge) {
    final lower = edge - step ~/ 4;
    int? word;
    for (var end = edge; end > lower; end--) {
      final unit = text.codeUnitAt(end - 1);
      if (endsParagraph(unit)) {
        // If a CRLF straddles the nominal edge, move both characters
        // together. Never leave the LF on a different selectable surface.
        return unit == 13 && text.codeUnitAt(end) == 10 ? end - 1 : end;
      }
      if (word == null && narrationSpace(unit)) word = end;
    }
    final safe = CharacterRange.at(text, word ?? edge).stringBeforeLength;
    if (safe >= lower) return safe;
    // An untrusted book can form one arbitrarily large combining sequence.
    // Preserve UTF-16 scalar boundaries and enforce the hard layout limit.
    final last = text.codeUnitAt(edge - 1);
    return last >= 0xd800 && last <= 0xdbff ? edge - 1 : edge;
  }
}
