typedef SpokenRange = ({int start, int end});

/// Resolve UTF-16 positions without retaining a word or sentence index. Native
/// callbacks normally move forward, so each passage is scanned once.
class SpeechPassages {
  SpeechPassages(this.text);
  final String text;
  SpokenRange? _paragraph;
  SpokenRange? _sentence;

  bool _line(int i) => endsParagraph(text.codeUnitAt(i));
  bool _space(int i) => narrationSpace(text.codeUnitAt(i));

  late final SpokenRange? first = _find(0, 1);

  // Count nonempty lines with a sparse index. Even a chapter of one million
  // tiny paragraphs needs fewer than 4,000 checkpoints and no copied strings.
  static const _step = 512;
  late final List<_Count> _counts = _index();
  List<_Count> _index() {
    final counts = <_Count>[(count: 0, fresh: true)];
    for (var start = 0; start < text.length; start += _step) {
      counts.add(
        _scan(counts.last, start, (start + _step).clamp(0, text.length)),
      );
    }
    return counts;
  }

  _Count _scan(_Count before, int start, int end) {
    var fresh = before.fresh;
    var count = before.count;
    for (var i = start; i < end; i++) {
      if (_line(i)) {
        fresh = true;
      } else if (fresh && !_space(i)) {
        count++;
        fresh = false;
      }
    }
    return (count: count, fresh: fresh);
  }

  ({int current, int total}) progress(int offset) {
    final total = _counts.last.count;
    if (total == 0) return (current: 0, total: 0);
    final end = (offset + 1).clamp(0, text.length);
    final i = end ~/ _step;
    final count = _scan(_counts[i], i * _step, end).count;
    return (current: count == 0 ? 1 : count, total: total);
  }

  /// Keep the original text, including blank lines, so native and web
  /// positions remain directly usable by seek, resume and highlighting.
  SpokenRange clip(SpokenRange first, int limit) {
    if (limit <= 0 || first.end - first.start >= limit) return first;
    final bound = (first.start + limit).clamp(0, text.length);
    var end = first.end;
    var i = end;
    while (i < bound) {
      while (i < bound && _space(i)) {
        i++;
      }
      if (i == bound) break;
      while (i < bound && !_line(i)) {
        i++;
      }
      if (i < text.length && !_line(i)) break;
      end = i;
    }
    return (start: first.start, end: end);
  }

  SpokenRange? highlightAt(
    int offset,
    int? mergedEnd, {
    required bool sentence,
  }) {
    if (offset >= 0 &&
        mergedEnd != null &&
        mergedEnd > offset &&
        mergedEnd <= text.length &&
        mergedEnd - offset <= 300) {
      return (start: offset, end: mergedEnd);
    }
    return at(offset, sentence: sentence);
  }

  SpokenRange? neighbor(int offset, {required bool forward}) {
    final passage = at(offset);
    if (passage == null) return null;
    return forward ? _find(passage.end, 1) : _find(passage.start - 1, -1);
  }

  /// Preserve the containing paragraph, even in its trailing whitespace.
  /// Across blank lines prefer the next paragraph, then the previous one.
  SpokenRange? atOrNear(int offset) {
    if (text.isEmpty) return null;
    final target = offset.clamp(0, text.length - 1);
    return at(target) ?? _find(target + 1, 1) ?? _find(target - 1, -1);
  }

  SpokenRange? _find(int offset, int direction) {
    var atIndex = offset;
    while (atIndex >= 0 && atIndex < text.length && _space(atIndex)) {
      atIndex += direction;
    }
    return at(atIndex);
  }

  SpokenRange? at(int offset, {bool sentence = false}) {
    if (offset < 0 || offset >= text.length || _line(offset)) return null;
    var paragraph = _paragraph;
    if (paragraph == null ||
        offset < paragraph.start ||
        offset >= paragraph.end) {
      var start = offset;
      var end = offset + 1;
      while (start > 0 && !_line(start - 1)) {
        start--;
      }
      while (end < text.length && !_line(end)) {
        end++;
      }
      while (start < end && _space(start)) {
        start++;
      }
      while (end > start && _space(end - 1)) {
        end--;
      }
      if (start == end) return null;
      _sentence = null;
      _paragraph = paragraph = (start: start, end: end);
    }
    if (!sentence) return paragraph;
    final last = _sentence;
    if (last != null && offset >= last.start && offset < last.end) return last;
    var start = last != null && offset >= last.end ? last.end : paragraph.start;
    int i = start;
    while (i < paragraph.end) {
      while (i < paragraph.end && _space(i)) {
        i++;
      }
      if (i == paragraph.end) break;
      start = i;
      while (i < paragraph.end) {
        final c = text.codeUnitAt(i++);
        if (!_terminal(c)) continue;
        while (i < paragraph.end && _terminal(text.codeUnitAt(i))) {
          i++;
        }
        while (i < paragraph.end && _closer(text.codeUnitAt(i))) {
          i++;
        }
        if (i == paragraph.end ||
            _space(i) ||
            c == 0x3002 ||
            c == 0xff01 ||
            c == 0xff1f) {
          break;
        }
      }
      if (offset < i || i == paragraph.end) {
        return _sentence = (start: start, end: i);
      }
    }
    return last ?? paragraph;
  }

  static bool _terminal(int c) => switch (c) {
    0x2e ||
    0x21 ||
    0x3f ||
    0x061f ||
    0x3002 ||
    0xff01 ||
    0xff1f ||
    0x0964 ||
    0x0965 => true,
    _ => false,
  };

  static bool _closer(int c) => switch (c) {
    0x22 ||
    0x27 ||
    0x29 ||
    0x5d ||
    0xbb ||
    0x2019 ||
    0x201d ||
    0x300d ||
    0x300f => true,
    _ => false,
  };
}

typedef _Count = ({int count, bool fresh});

bool endsParagraph(int unit) => switch (unit) {
  10 || 13 || 0x2028 || 0x2029 => true,
  _ => false,
};

bool narrationSpace(int c) {
  return c <= 32 ||
      c == 0x85 ||
      c == 0xa0 ||
      c == 0x1680 ||
      c >= 0x2000 && c <= 0x200a ||
      c == 0x2028 ||
      c == 0x2029 ||
      c == 0x202f ||
      c == 0x205f ||
      c == 0x3000 ||
      c == 0xfeff;
}
