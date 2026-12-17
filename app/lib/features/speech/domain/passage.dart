typedef SpokenRange = ({int start, int end});

/// Resolve UTF-16 positions without retaining a word or sentence index. Native
/// callbacks normally move forward, so each passage is scanned once.
class SpeechPassages {
  SpeechPassages(this.text);
  final String text;
  SpokenRange? _paragraph;
  SpokenRange? _sentence;

  bool _line(int i) => switch (text.codeUnitAt(i)) {
    10 || 13 || 0x2028 || 0x2029 => true,
    _ => false,
  };

  bool _space(int i) {
    final c = text.codeUnitAt(i);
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

  late final SpokenRange? first = _find(0, 1);

  // Index only non-empty line starts. Empty separators never become spoken
  // paragraphs, and repeated word events cost logarithmic time without
  // allocating the chapter as a list of substrings.
  late final List<int> _starts = _paragraphStarts();
  List<int> _paragraphStarts() {
    final starts = <int>[];
    var fresh = true;
    for (var i = 0; i < text.length; i++) {
      if (_line(i)) {
        fresh = true;
      } else if (fresh && !_space(i)) {
        starts.add(i);
        fresh = false;
      }
    }
    return starts;
  }

  ({int current, int total}) progress(int offset) {
    final total = _starts.length;
    if (total == 0) return (current: 0, total: 0);
    var low = 0;
    var high = total;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_starts[middle] <= offset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return (current: low == 0 ? 1 : low, total: total);
  }

  SpokenRange? neighbor(int offset, {required bool forward}) {
    final passage = at(offset);
    if (passage == null) return null;
    return forward ? _find(passage.end, 1) : _find(passage.start - 1, -1);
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
