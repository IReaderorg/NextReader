import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/domain/passage.dart';
import 'package:nextreader/features/speech/domain/playback.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

import 'playback_test.dart' show TestSpeech;

final class _MeasuredPassages extends SpeechPassages {
  _MeasuredPassages(super.text);

  int lookups = 0;

  @override
  SpokenRange? at(int offset, {bool sentence = false}) {
    lookups++;
    return super.at(offset, sentence: sentence);
  }
}

void main() {
  test('a blank line needs at most three paragraph lookups per seek', () {
    final gap = ' \t\u00a0\u2007' * 256;
    final text = 'One\n$gap\r\n  🌲 Tree  \u2029$gap';
    final start = text.indexOf('🌲');
    final tree = (start: start, end: start + '🌲 Tree'.length);
    for (final offset in [4 + gap.length ~/ 2, text.length + 1]) {
      final passages = _MeasuredPassages(text);
      expect(passages.atOrNear(offset), tree);
      // The direct paragraph, then at most one lookup in each direction.
      expect(passages.lookups, lessThanOrEqualTo(3));
    }
  });

  test(
    'seeking keeps the current line before trying forward then backward',
    () {
      const text = '  One  \r\n \u2028  🌲 Tree  \u2029 \t';
      final passages = SpeechPassages(text);
      const one = (start: 2, end: 5);
      final start = text.indexOf('🌲');
      final tree = (start: start, end: start + '🌲 Tree'.length);
      expect(passages.atOrNear(-100), one);
      expect(passages.atOrNear(one.end), one);
      expect(passages.atOrNear(text.indexOf('\r')), tree);
      expect(passages.atOrNear(text.indexOf('\u2028')), tree);
      expect(passages.atOrNear(start + 1), tree);
      expect(passages.atOrNear(text.length), tree);
      expect(passages.atOrNear(0), one);
      expect(SpeechPassages('').atOrNear(0), isNull);
      expect(SpeechPassages(' \r\n\u2000\u2028\t').atOrNear(3), isNull);
    },
  );

  test('chapter progress counts nonempty multilingual paragraphs with signed jumps', () {
    final ranges = SpeechPassages(
      '   Alpha\n \n\rBeta\r\n\u2028  😊\u2029\u2029Omega  ',
    );
    expect(ranges.progress(0), (current: 1, total: 4));
    expect(ranges.progress(ranges.text.indexOf('😊')), (current: 3, total: 4));
    expect(ranges.progress(ranges.text.indexOf('Beta')), (
      current: 2,
      total: 4,
    ));
    expect(ranges.progress(ranges.text.length), (current: 4, total: 4));
    expect(SpeechPassages('\n   ').progress(1), (current: 0, total: 0));
  });

  test('idle navigation skips blanks and uses the same paragraph boundaries as tapping', () {
    const text = '  First.\r\n\r\n  🌲 Second.\u2028Last.  ';
    final passages = SpeechPassages(text);
    final first = passages.first!;
    expect(text.substring(first.start, first.end), 'First.');
    expect(passages.neighbor(first.start, forward: false), isNull);
    final second = passages.neighbor(first.start, forward: true)!;
    expect(text.substring(second.start, second.end), '🌲 Second.');
    final last = passages.neighbor(second.end - 1, forward: true)!;
    expect(last, passages.at(text.indexOf('Last')));
    expect(passages.neighbor(last.start, forward: false), second);
    expect(passages.neighbor(last.start, forward: true), isNull);
    expect(SpeechPassages(' \n ').first, isNull);
  });
  test(
    'spoken paragraph and sentence ranges preserve original UTF-16 boundaries',
    () {
      const text = '  A 🌲 tree. Then?\r\n\r\n  کتاب؟ بعد!\n今日。明日。';
      final passages = SpeechPassages(text);
      String at(String fragment, {bool sentence = true}) {
        final span = passages.at(text.indexOf(fragment), sentence: sentence)!;
        return text.substring(span.start, span.end);
      }

      expect(at('tree'), 'A 🌲 tree.');
      expect(at('Then'), 'Then?');
      expect(at('بعد'), 'بعد!');
      expect(at('明日'), '明日。');
      expect(at('🌲', sentence: false), 'A 🌲 tree. Then?');
      expect(passages.at(text.length), isNull);
      expect(passages.at(-1), isNull);
      expect(passages.at(text.indexOf('\r')), isNull);
      expect(passages.at(text.indexOf('کتاب'))!.start, text.indexOf('کتاب'));
    },
  );

  test('long punctuation, repeated offsets and jumping back are bounded', () {
    final first = '!' * 48000;
    final text = 'Chapter. $first End!\nFinal';
    final passages = SpeechPassages(text);
    final selected = passages.at(900, sentence: true)!;
    expect(selected.end, first.length + 9);
    expect(passages.at(1000, sentence: true), selected);
    expect(
      passages.at(text.indexOf('End'), sentence: true)!.start,
      text.indexOf('End'),
    );
    expect(passages.at(1, sentence: true)!.end, 8);
    expect(passages.at(1)!.end, text.indexOf('\n'));
  });

  test(
    'explicit play starts where tapped and resume never resends chapter text',
    () async {
      const chapter = Narration(title: 'Chapter', text: 'One.\nNext.');
      final service = TestSpeech();
      final toggle = ToggleNarration(service);
      await toggle(chapter, const SpeechState(), offset: 5);
      expect(service.lastOffset, 5);
      await toggle(
        chapter,
        SpeechState(chapterId: chapter.id, phase: SpeechPhase.paused),
        offset: 0,
      );
      expect(service.starts, 1);
      expect(service.actions, [SpeechAction.resume]);
    },
  );
}
