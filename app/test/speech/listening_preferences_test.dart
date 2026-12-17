import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/data/listening_store.dart';
import 'package:nextreader/features/speech/domain/listening_preferences.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/spoken_paragraph.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart'
    show leavingSpeechReader;
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show TestSpeech;

class _Unavailable extends TestSpeech {
  @override
  Future<void> command(SpeechAction action) async {
    throw PlatformException(code: 'unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const chapter = Narration(
    title: 'Here',
    text: 'The sky. Two birds!\nThen rain.',
  );
  final state = SpeechState(
    phase: SpeechPhase.speaking,
    chapterId: chapter.id,
    offset: 12,
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'IReader defaults survive partial changes and process restarts',
    () async {
      final settings = ListeningPreferences(LocalListeningStore());
      await settings.load();
      expect(settings.value.autoNext, isFalse);
      expect(settings.value.pauseOnExit, isTrue);
      expect(settings.value.highlight, isTrue);
      expect(settings.value.sentences, isFalse);
      await settings.update(autoNext: true, pauseOnExit: false);
      await settings.update(sentences: true);
      final second = ListeningPreferences(LocalListeningStore());
      await second.load();
      expect(second.value.autoNext, isTrue);
      expect(second.value.pauseOnExit, isFalse);
      expect(second.value.sentences, isTrue);
      expect(second.value.highlight, isTrue);
    },
  );

  test('only leaving the matching active reader can pause a player', () async {
    final settings = ListeningPreferences(LocalListeningStore());
    await settings.load();
    final speech = TestSpeech();
    await settings.leave(speech, state, matches: false);
    await settings.leave(speech, const SpeechState(), matches: true);
    await settings.leave(
      speech,
      SpeechState(phase: SpeechPhase.paused, chapterId: chapter.id),
      matches: true,
    );
    expect(speech.actions, isEmpty);
    await settings.leave(speech, state, matches: true);
    expect(speech.actions, [SpeechAction.pause]);
    await settings.leave(_Unavailable(), state, matches: true);
    await settings.update(pauseOnExit: false);
    await settings.leave(speech, state, matches: true);
    expect(speech.actions, [SpeechAction.pause]);
    await leavingSpeechReader(chapter);
  });

  test(
    'paragraph and sentence focus change immediately during a pause',
    () async {
      final settings = ListeningPreferences(LocalListeningStore());
      await settings.load();
      final events = StreamController<SpeechState>.broadcast(sync: true);
      final ranges = <TextRange?>[];
      final subscription = paragraphHighlights(
        chapter,
        events.stream,
        preferences: settings,
      ).listen(ranges.add);
      events.add(
        SpeechState(
          phase: SpeechPhase.paused,
          chapterId: chapter.id,
          offset: 12,
        ),
      );
      await pumpEventQueue();
      expect(ranges, [const TextRange(start: 0, end: 19)]);
      await settings.update(sentences: true);
      await pumpEventQueue();
      expect(ranges.last, const TextRange(start: 9, end: 19));
      await settings.update(highlight: false);
      await pumpEventQueue();
      expect(ranges.last, isNull);
      await settings.update(highlight: true);
      await pumpEventQueue();
      expect(ranges.last, const TextRange(start: 9, end: 19));
      await subscription.cancel();
      await events.close();
    },
  );
}
