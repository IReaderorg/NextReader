import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/domain/playback_controls.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

import 'package:nextreader/features/speech/presentation/text_windows.dart';

import 'playback_test.dart' show TestSpeech;

void main() {
  const opened = Narration(title: 'One', text: 'One\nTwo\nThree');
  const next = Narration(title: 'Two', text: 'Early\nLater');

  test(
    'idle jumps are local and an explicit paragraph controls the next start',
    () async {
      final speech = TestSpeech();
      final controls = PlaybackControls(
        opened: opened,
        repository: speech,
        load: (offset) async => offset == 1 ? next : opened,
        available: (offset) => offset >= 0 && offset <= 1,
      );
      controls.update(const SpeechState());
      await controls.jump(1);
      await controls.step(true)!();
      expect(controls.cursor, 6);
      expect(controls.selected, same(next));
      expect(speech.actions, isEmpty);
      expect(speech.starts, 0);
      expect(speech.switches, isEmpty);
      await controls.toggle();
      expect(speech.lastOffset, 6);
      expect(speech.starts, 1);
      controls.update(
        SpeechState(chapterId: next.id, phase: SpeechPhase.paused, offset: 6),
      );
      await controls.seek(0);
      expect(speech.seeks, [(next.id, 0)]);
      await controls.toggle();
      expect(speech.actions, [SpeechAction.resume]);
      controls.detach();
    },
  );

  test(
    'an abandoned chapter load cannot replace a paused or stopped book',
    () async {
      final speech = TestSpeech();
      final delayed = Completer<Narration?>();
      final controls = PlaybackControls(
        opened: opened,
        repository: speech,
        load: (_) => delayed.future,
        available: (_) => true,
      );
      controls.update(
        SpeechState(chapterId: opened.id, phase: SpeechPhase.paused),
      );
      final request = controls.jump(1);
      controls.detach();
      delayed.complete(next);
      await request;
      expect(controls.selected, same(opened));
      expect(speech.actions, isEmpty);
      expect(speech.switches, isEmpty);
    },
  );

  test('a giant one-line chapter follows the active native region without changing paragraph skips', () {
    final chapter = Narration(title: 'long', text: 'a' * 2000000);
    final controls = PlaybackControls(
      opened: chapter,
      repository: TestSpeech(),
    );
    controls.update(
      SpeechState(
        chapterId: chapter.id,
        phase: SpeechPhase.speaking,
        offset: 1765432,
      ),
    );
    final focus = TextWindows(
      chapter.text,
      step: 256,
    ).focus(controls.cursor, controls.passages.at(controls.cursor))!;
    expect(focus.start, lessThanOrEqualTo(1765432));
    expect(focus.end, greaterThan(1765432));
    expect(focus.end - focus.start, lessThanOrEqualTo(320));
    expect(controls.passages.progress(controls.cursor), (current: 1, total: 1));
    expect(controls.step(true), isNull);
    controls.detach();
  });
}
