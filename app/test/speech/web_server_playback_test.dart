import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/speech/data/web_server_playback.dart';
import 'package:omnira/features/speech/data/web_speech_controller.dart';
import 'package:omnira/features/speech/data/web_speech_voices.dart';
import 'package:omnira/features/speech/domain/server_session.dart';
import 'package:omnira/features/speech/domain/speech.dart';
import 'package:omnira/features/speech/domain/speech_server.dart';
import 'package:omnira/features/speech/domain/voices.dart';

class _Driver implements WebSpeechDriver {
  @override
  bool get isSupported => true;
  @override
  Future<WebSpeechVoices> listVoices() async => WebSpeechVoices(const [
    WebVoiceInfo(uri: 'local', name: 'Sample', tag: 'en', localService: true),
  ]);
  @override
  void cancel() {}
  final calls = <String>[];
  @override
  void speak({
    required String text,
    required double rate,
    required double pitch,
    required DeviceVoice voice,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String) onError,
  }) {
    calls.add(text);
    onStart();
  }
}

class _Synthesis implements SpeechSynthesis {
  final passages = <String>[];
  final destinations = <SpeechServer>[];
  int cancellations = 0;
  Future<Uint8List> Function()? delayed;
  @override
  Future<Uint8List> render(SpeechServer server, String passage) async {
    destinations.add(server);
    passages.add(passage);
    return await delayed?.call() ?? Uint8List.fromList([passages.length]);
  }

  @override
  void cancel() => cancellations++;
}

class _Audio implements WebAudioOutput {
  Completer<void>? active;
  final played = <int>[];
  final rates = <double>[];
  bool unavailable = false;
  @override
  Future<void> prepare() async {
    if (unavailable) throw StateError('audio locked');
  }

  @override
  Future<void> play(
    Uint8List audio, {
    required double rate,
    required void Function() onStart,
  }) async {
    played.add(audio.single);
    rates.add(rate);
    active = Completer<void>();
    onStart();
    await active!.future;
  }

  @override
  void stop() {
    active?.complete();
    active = null;
  }

  @override
  Future<void> dispose() async => stop();
}

const _provider = SpeechServer(
  kind: ServerKind.coqui,
  address: 'https://speech.example.org/api/tts',
);
const _chapter = Narration(
  bookId: 7,
  title: 'Private',
  text: 'First.\n\nLast.',
);

void main() {
  test('a server chapter never falls back to a browser voice', () async {
    final driver = _Driver();
    final player = WebSpeechController(driver);
    addTearDown(player.dispose);
    final states = <SpeechState>[];
    final events = player.changes.listen(states.add);
    addTearDown(events.cancel);
    await pumpEventQueue();
    await player.play(_chapter.using(_provider));
    await pumpEventQueue();
    expect(driver.calls, isEmpty);
    expect(states.last.phase, SpeechPhase.failed);
    expect(states.last.serverIssue, SpeechIssue.unavailable);
  });

  group('Browser WAV playback', () {
    late _Driver driver;
    late _Audio audio;
    late _Synthesis engine;
    late ServerSession session;
    late WebSpeechController player;
    late List<SpeechState> states;
    late List<String> split;
    late DateTime now;

    setUp(() async {
      driver = _Driver();
      audio = _Audio();
      engine = _Synthesis();
      session = ServerSession(engine);
      split = [];
      now = DateTime.utc(2026);
      player = WebSpeechController(
        driver,
        clock: () => now,
        server: WebServerPlayback(session, audio, (text) async {
          split.add(text);
          return [300, 304, text.length];
        }),
      );
      addTearDown(player.dispose);
      states = [];
      final events = player.changes.listen(states.add);
      addTearDown(events.cancel);
      await pumpEventQueue();
    });

    test(
      'only authorized passages use the selected server, including auto-next',
      () async {
        await player.play(_chapter.using(_provider));
        await pumpEventQueue();
        expect(engine.passages, ['First.']);
        expect(audio.played, [1]);
        expect(states.last.phase, SpeechPhase.speaking);
        const next = Narration(bookId: 7, title: 'II', text: 'Next chapter.');
        const other = Narration(bookId: 8, title: 'Other', text: 'Private.');
        expect(await player.switchChapter(_chapter.id, other), isFalse);
        await player.enqueue(_chapter.id, next);
        await player.enqueue(_chapter.id, other);
        for (var advance = 0; advance < 3; advance++) {
          audio.stop();
          await pumpEventQueue();
        }
        expect(engine.passages, ['First.', 'Last.', 'Next chapter.']);
        expect(engine.destinations, everyElement(same(_provider)));
        expect(driver.calls, isEmpty);
        expect(split, isEmpty);
        expect(session.active, isNull);
        expect(states.last.phase, SpeechPhase.idle);
        await player.command(SpeechAction.start);
        await pumpEventQueue();
        expect(engine.passages, hasLength(3));
        await player.play(_chapter);
        await pumpEventQueue();
        expect(driver.calls, ['First.']);
      },
    );

    test('an oversized paragraph uses one engine split and resumes only its current part', () async {
      final first = 'A' * 300;
      final last = 'B' * 270;
      final text = '$first    $last';
      await player.play(
        Narration(bookId: 7, title: 'I', text: text, server: _provider),
      );
      await pumpEventQueue();
      expect(engine.passages, [first]);
      audio.stop();
      await pumpEventQueue();
      expect(engine.passages, [first, last]);
      await player.command(SpeechAction.pause);
      await player.configure(rate: 1.5);
      await player.command(SpeechAction.resume);
      await pumpEventQueue();
      expect(split, [text]);
      expect(engine.passages, [first, last, last]);
      expect(audio.rates, [1.0, 1.0, 1.5]);
      expect(states.last.phase, SpeechPhase.speaking);
      await player.command(SpeechAction.stop);
      await player.command(SpeechAction.resume);
      await pumpEventQueue();
      expect(session.active, isNull);
      expect(engine.passages, hasLength(3));
    });

    test(
      'seeking cancels an outstanding request and discards late audio',
      () async {
        final pending = Completer<Uint8List>();
        engine.delayed = () => pending.future;
        await player.play(_chapter.using(_provider));
        await pumpEventQueue();
        expect(states.last.phase, SpeechPhase.preparing);
        engine.delayed = null;
        await player.seekTo(_chapter.id, _chapter.text.indexOf('Last'));
        await pumpEventQueue();
        pending.complete(Uint8List.fromList([90]));
        await pumpEventQueue();
        expect(engine.cancellations, 1);
        expect(engine.passages, ['First.', 'Last.']);
        expect(audio.played, [2]);
        expect(states.last.phase, SpeechPhase.speaking);
      },
    );

    test('late synthesis cannot output a passage past sleep', () async {
      final pending = Completer<Uint8List>();
      engine.delayed = () => pending.future;
      await player.configure(minutes: 1);
      await player.play(_chapter.using(_provider));
      await pumpEventQueue();
      expect(engine.passages, ['First.']);
      now = now.add(const Duration(minutes: 2));
      pending.complete(Uint8List.fromList([50]));
      await pumpEventQueue();
      expect(audio.played, isEmpty);
      expect(states.last.phase, SpeechPhase.paused);
      expect(states.last.offset, 0);
      engine.delayed = null;
      await player.command(SpeechAction.resume);
      await pumpEventQueue();
      expect(engine.passages, ['First.', 'First.']);
      expect(audio.played, [2]);
    });

    test('background expiry prevents synthesis of the next split', () async {
      final first = 'A' * 300;
      final last = 'B' * 32;
      final text = '$first    $last';
      await player.configure(minutes: 1);
      await player.play(
        Narration(bookId: 7, title: 'I', text: text, server: _provider),
      );
      await pumpEventQueue();
      expect(audio.played, [1]);
      now = now.add(const Duration(minutes: 1));
      audio.stop();
      await pumpEventQueue();
      expect(states.last.phase, SpeechPhase.paused);
      expect(engine.passages, [first]);
      await player.command(SpeechAction.resume);
      await pumpEventQueue();
      expect(engine.passages, [first, last]);
    });

    test('an unavailable audio device prevents synthesis', () async {
      audio.unavailable = true;
      await player.play(_chapter.using(_provider));
      await pumpEventQueue();
      expect(engine.passages, isEmpty);
      expect(session.active, isNull);
      expect(states.last.serverIssue, SpeechIssue.unavailable);
      expect(states.last.error, isNull);
    });

    test('a server failure releases consent and cannot fall back or retry automatically', () async {
      engine.delayed = () async => throw const SynthesisFailure(
        'render',
        'private detail',
        SpeechIssue.timeout,
      );
      await player.play(_chapter.using(_provider));
      await pumpEventQueue();
      expect(states.last.phase, SpeechPhase.failed);
      expect(states.last.serverIssue, SpeechIssue.timeout);
      expect(states.last.error, isNull);
      expect(session.active, isNull);
      await player.command(SpeechAction.resume);
      await player.command(SpeechAction.start);
      await pumpEventQueue();
      expect(driver.calls, isEmpty);
      expect(engine.passages, ['First.']);
    });
  });
}
