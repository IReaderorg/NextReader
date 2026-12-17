import 'package:characters/characters.dart';
import 'package:nextreader/features/speech/presentation/text_windows.dart';
import 'package:nextreader/features/speech/domain/passage.dart';

void _check(bool value, String reason) {
  if (!value) throw StateError(reason);
}

void verifyWindows() {
  final stride = TextWindows.stride;
  final mixed = [
    '',
    'a',
    'one\r\ntwo\nthree',
    '${'A' * (stride - 1)}\r\nNext',
    '${'C' * (stride - 1)}e\u0301Next',
    '${'B' * (stride - 1)}😊Next',
    '${'X' * (stride - 3)}👩🏽‍💻 سلام',
    '${'Y' * (stride - 2)}🇰🇷next',
    '    \t\n\r\n\u2028\u2029' * 700,
    'مرحبا.\n\n Chapter 山. 🐈\r\n' * 700,
    'a' * 2000000,
  ];
  for (final text in mixed) {
    final windows = TextWindows(text);
    _check(
      windows.count == (text.length + stride - 1) ~/ stride,
      'window count',
    );
    var next = 0;
    for (var i = 0; i < windows.count; i++) {
      final range = windows.range(i);
      _check(range.start == next, 'no skipped or duplicate code units');
      _check(range.end > range.start, 'a nonempty window');
      _check(
        range.end - range.start <= TextWindows.maximum,
        'the render budget was exceeded',
      );
      _check(
        CharacterRange.at(text, range.end).stringBeforeLength == range.end,
        'grapheme split',
      );
      _check(windows.indexOf(range.start) == i, 'wrong first offset');
      _check(windows.indexOf(range.end - 1) == i, 'wrong last offset');
      next = range.end;
    }
    _check(next == text.length, 'missing end');
    if (text.isNotEmpty) {
      _check(windows.indexOf(-1) == 0, 'negative position');
      _check(
        windows.indexOf(text.length) == windows.count - 1,
        'finished position',
      );
    }
  }
  final split = TextWindows('${'A' * (stride - 64)}\r\n${'B' * 170}');
  _check(split.range(0).end == stride - 62, 'prefer the end of a paragraph');
}

void verifyPositions() {
  // A 2 million character chapter with one million lines must not allocate
  // a million text widgets or keep a full int list for all its paragraphs.
  const count = 1000000;
  final passages = SpeechPassages('x\n' * count);
  for (final i in [
    999999,
    0,
    100,
    2047,
    2048,
    199,
    500000,
    7,
    501,
    0,
    256,
    257,
  ]) {
    final position = passages.progress(2 * i);
    _check(
      position.current == i + 1 && position.total == count,
      'wrong progress at $i',
    );
  }
  final shifted = SpeechPassages('${' ' * 2100}abc\r\n \n \txy\u2028\u2029z');
  _check(shifted.progress(0) == (current: 1, total: 3), 'leading whitespace');
  _check(
    shifted.progress(shifted.text.indexOf('xy')) == (current: 2, total: 3),
    'trimmed progress',
  );
}

void main() {
  verifyWindows();
  verifyPositions();
}
