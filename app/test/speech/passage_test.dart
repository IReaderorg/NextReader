import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/domain/passage.dart';
import 'package:nextreader/features/speech/domain/playback.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

import 'playback_test.dart' show TestSpeech;

void main() {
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
