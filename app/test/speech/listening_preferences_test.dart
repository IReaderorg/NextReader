import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/speech/data/listening_store.dart';
import 'package:omnira/features/speech/domain/listening_preferences.dart';
import 'package:omnira/features/speech/domain/speech.dart';
import 'package:omnira/features/speech/presentation/spoken_paragraph.dart';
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
      expect(settings.value.pauseOnExit, isFalse);
      expect(settings.value.highlight, isTrue);
      expect(settings.value.sentences, isFalse);
      await settings.update(autoNext: true, pauseOnExit: true);
      await settings.update(sentences: true);
      final second = ListeningPreferences(LocalListeningStore());
      await second.load();
      expect(second.value.autoNext, isTrue);
      expect(second.value.pauseOnExit, isTrue);
      expect(second.value.sentences, isTrue);
      expect(second.value.highlight, isTrue);
    },
  );

  test('legacy default pauseOnExit migrates to background playback', () async {
    SharedPreferences.setMockInitialValues({
      'speech.playback.v1': '{"pauseOnExit":true,"autoNext":true}',
    });
    final migrated = ListeningPreferences(LocalListeningStore());
    await migrated.load();
    expect(migrated.value.pauseOnExit, isFalse);
    expect(migrated.value.autoNext, isTrue);
  });

  test('the IReader listening palette, immersive mode, size and alignment persist independently', () async {
    final prefs = ListeningPreferences(LocalListeningStore());
    await prefs.load();
    expect(prefs.value.immersive, isFalse);
    expect(prefs.value.style.size, 18);
    expect(prefs.value.style.custom, isFalse);
    expect(prefs.value.style.background, 0xff1e1e1e);
    expect(prefs.value.style.current, 0xffffffff);
    expect(prefs.value.style.other, 0xff808080);
    expect(prefs.value.style.mark, 0);
    final next = prefs.value.style.copyWith(
      custom: true,
      size: 22,
      mark: 0xffeeddbb,
      alignment: ProseAlignment.right,
    );
    await prefs.update(style: next, immersive: true);
    await prefs.update(autoNext: true);
    final fresh = ListeningPreferences(LocalListeningStore());
    await fresh.load();
    expect(fresh.value.style.alignment, ProseAlignment.right);
    expect(fresh.value.style.size, 22);
    expect(fresh.value.style.mark, 0xffeeddbb);
    expect(fresh.value.immersive, isTrue);
    SharedPreferences.setMockInitialValues({
      'speech.playback.v1': '{"size":-50,"mark":-1,"background":"bad","alignment":"bad","pauseOnExit":false}',
    });
    final malformed = ListeningPreferences(LocalListeningStore());
    await malformed.load();
    expect(malformed.value.style.size, 18);
    expect(malformed.value.style.mark, 0);
    expect(malformed.value.style.alignment, ProseAlignment.left);
    expect(malformed.value.style.background, 0xff1e1e1e);
    expect(malformed.value.pauseOnExit, isFalse);
  });

  test('only leaving a matching listening screen can pause a player', () async {
    final settings = ListeningPreferences(LocalListeningStore());
    await settings.load();
    final speech = TestSpeech();
    // Default keeps TTS playing in the background when pressing Back.
    await settings.leave(speech, state, matches: true);
    expect(speech.actions, isEmpty);
    await settings.update(pauseOnExit: true);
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
