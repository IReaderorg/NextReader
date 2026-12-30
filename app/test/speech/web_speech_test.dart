import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/speech/data/listening_store.dart';
import 'package:omnira/features/speech/data/web_speech_controller.dart';
import 'package:omnira/features/speech/data/web_speech_voices.dart';
import 'package:omnira/features/speech/domain/listening_preferences.dart';
import 'package:omnira/features/speech/domain/narration_sequence.dart';
import 'package:omnira/features/speech/domain/speech.dart';
import 'package:omnira/features/speech/domain/voices.dart';
import 'package:omnira/features/speech/presentation/speech_sheet.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'narration_identity_test.dart' show repeatedBook;
import 'sheet_test.dart' show expandedTransport;

typedef _SpokenCall = ({
  String text,
  double rate,
  double pitch,
  DeviceVoice voice,
  void Function() onStart,
  void Function() onEnd,
  void Function(String error) onError,
});

final class _FakeDriver implements WebSpeechDriver {
  _FakeDriver({this.isSupported = true, this.voices = const []});

  @override
  final bool isSupported;

  List<WebVoiceInfo> voices;
  final calls = <_SpokenCall>[];
  int cancelCount = 0;
  int loads = 0;
  Future<void>? ready;

  @override
  Future<WebSpeechVoices> listVoices() async {
    loads++;
    final pending = ready;
    if (pending != null) await pending;
    return WebSpeechVoices(voices);
  }

  @override
  void speak({
    required String text,
    required double rate,
    required double pitch,
    required DeviceVoice voice,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String error) onError,
  }) {
    if (WebSpeechVoices(voices).indexOf(voice) == null) {
      onError(webVoiceUnavailable);
      return;
    }
    calls.add((
      text: text,
      rate: rate,
      pitch: pitch,
      voice: voice,
      onStart: onStart,
      onEnd: onEnd,
      onError: onError,
    ));
  }

  @override
  void cancel() {
    cancelCount++;
  }
}

void main() {
  const local = WebVoiceInfo(
    uri: 'en-local',
    name: 'Alex Local',
    tag: 'en-US',
    localService: true,
  );
  const online = WebVoiceInfo(
    uri: 'en-cloud',
    name: 'Aria Online',
    tag: 'en-US',
    localService: false,
  );
  const sampleVoices = [local, online];

  const chapter1 = Narration(
    bookId: 1,
    title: 'Chapter 1',
    text: 'First paragraph.\n\nSecond paragraph.\n\nThird paragraph.',
  );

  const chapter2 = Narration(
    bookId: 1,
    title: 'Chapter 2',
    text: 'Opening of chapter two.\n\nEnding of chapter two.',
  );

  test(
    'duplicate chapters keep independent web positions and reject stale seek',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final first = repeatedBook().opened;
      final second = repeatedBook(index: 1).opened;
      final private = repeatedBook(remember: false).opened;
      final last = first.text.indexOf('Last.');

      await controller.play(first, offset: last);
      await pumpEventQueue();
      expect(driver.calls.last.text, 'Last.');
      await controller.command(SpeechAction.stop);
      await controller.play(second);
      await pumpEventQueue();
      expect(driver.calls.last.text, 'First.');
      expect(await controller.seekTo(first.id, last), isFalse);
      expect(await controller.seekTo(private.id, last), isFalse);
      await controller.command(SpeechAction.stop);

      await controller.play(private);
      await pumpEventQueue();
      expect(driver.calls.last.text, 'First.');
      await controller.command(SpeechAction.stop);
      await controller.play(first);
      await pumpEventQueue();
      expect(driver.calls.last.text, 'Last.');
    },
  );

  for (final end in ['stop', 'completion', 'failure']) {
    test(
      'late listening controls cannot change the cursor after $end',
      () async {
        final driver = _FakeDriver(voices: sampleVoices);
        final states = <SpeechState>[];
        final controller = WebSpeechController(driver, onState: states.add);
        addTearDown(controller.dispose);
        final second = chapter1.text.indexOf('Second');
        final third = chapter1.text.indexOf('Third');
        await controller.play(
          chapter1,
          offset: end == 'completion' ? third : second,
        );
        final last = driver.calls.single;
        switch (end) {
          case 'stop':
            await controller.command(SpeechAction.stop);
          case 'completion':
            last.onEnd();
          case 'failure':
            last.onError('interrupted');
        }

        // A hardware command or a delayed chapter load can still carry the
        // retained resume ID before the player receives the terminal report.
        final terminal = states.last;
        expect(terminal.chapterId, chapter1.id);
        expect(terminal.hasPosition, end != 'completion');
        await controller.command(SpeechAction.previous);
        await controller.command(SpeechAction.next);
        expect(await controller.seekTo(chapter1.id, 0), isFalse);
        expect(await controller.switchChapter(chapter1.id, chapter2), isFalse);
        expect(states.last, same(terminal));

        await controller.play(chapter1);
        expect(
          driver.calls.last.text,
          end == 'completion' ? 'First paragraph.' : 'Second paragraph.',
        );
      },
    );
  }

  test(
    'a delayed completion cannot start a queued chapter past sleep',
    () async {
      var now = DateTime.utc(2026);
      final driver = _FakeDriver(voices: sampleVoices);
      final states = <SpeechState>[];
      final controller = WebSpeechController(
        driver,
        clock: () => now,
        onState: states.add,
      );
      addTearDown(controller.dispose);
      final last = chapter1.text.indexOf('Third');
      await controller.play(chapter1, offset: last);
      await controller.enqueue(chapter1.id, chapter2);
      await controller.configure(minutes: 1);
      final retired = driver.calls.single;
      now = now.add(const Duration(minutes: 1));
      retired.onEnd();
      retired.onError('interrupted');
      expect(driver.calls, hasLength(1));
      expect(states.last.phase, SpeechPhase.paused);
      expect(states.last.chapterId, chapter1.id);
      expect(states.last.offset, last);
      expect(states.last.sleepDeadline, isNull);
      expect(states.last.minutes, 0);
      await controller.command(SpeechAction.resume);
      expect(driver.calls.last.text, 'Third paragraph.');
      driver.calls.last.onEnd();
      expect(driver.calls.last.text, 'Opening of chapter two.');
      expect(states.last.chapterId, chapter2.id);
    },
  );

  test('late hardware commands cannot restart a disposed player', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    final states = <SpeechState>[];
    final controller = WebSpeechController(driver, onState: states.add);
    await controller.play(chapter1);
    final call = driver.calls.single;
    await controller.dispose();
    final count = driver.cancelCount;
    final state = states.last;
    call.onEnd();
    call.onError('interrupted');
    await controller.command(SpeechAction.next);
    await controller.command(SpeechAction.resume);
    await controller.command(SpeechAction.stop);
    expect(await controller.switchChapter(chapter1.id, chapter2), isFalse);
    expect(await controller.seekTo(chapter1.id, 0), isFalse);
    await controller.configure(rate: 1.5);
    await controller.play(chapter2);
    await controller.dispose();
    expect(driver.cancelCount, count);
    expect(driver.calls, hasLength(1));
    expect(states.last, same(state));
  });

  test('cancel during speaking publication prevents stale output', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    late WebSpeechController controller;
    final states = <SpeechState>[];
    controller = WebSpeechController(
      driver,
      onState: (state) {
        states.add(state);
        if (state.phase == SpeechPhase.speaking) {
          unawaited(controller.command(SpeechAction.pause));
        }
      },
    );
    addTearDown(controller.dispose);
    await controller.play(chapter1);
    expect(states.last.phase, SpeechPhase.paused);
    expect(driver.calls, isEmpty);
  });

  test('a delayed voice list cannot outlive a sleep deadline', () async {
    var now = DateTime.utc(2026);
    final gate = Completer<void>();
    final driver = _FakeDriver(voices: sampleVoices)..ready = gate.future;
    final states = <SpeechState>[];
    final controller = WebSpeechController(
      driver,
      clock: () => now,
      onState: states.add,
    );
    addTearDown(controller.dispose);
    await controller.configure(minutes: 1);
    final starting = controller.play(chapter1);
    now = now.add(const Duration(minutes: 2));
    gate.complete();
    await starting;
    expect(driver.calls, isEmpty);
    expect(states.last.phase, SpeechPhase.paused);
    expect(states.last.offset, 0);
  });

  test('late driver events cannot revive a completed chapter', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    final states = <SpeechState>[];
    final controller = WebSpeechController(driver, onState: states.add);
    addTearDown(controller.dispose);
    await controller.play(chapter1, offset: chapter1.text.indexOf('Third'));
    final last = driver.calls.single;
    last.onEnd();
    final finished = states.last;
    expect(finished.phase, SpeechPhase.idle);
    last.onStart();
    last.onError('late');
    last.onEnd();
    expect(states.last, same(finished));
  });

  test('private narration retires on stop and completion, not pause', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);
    final states = <SpeechState>[];
    final sub = controller.changes.listen(states.add);
    addTearDown(sub.cancel);
    final chapter = repeatedBook(remember: false).opened;
    final end = chapter.text.indexOf('Last.');

    for (final stop in [true, false]) {
      await controller.play(chapter, offset: end);
      await controller.command(SpeechAction.pause);
      await pumpEventQueue();
      expect(states.last.chapterId, chapter.id);
      expect(states.last.offset, end);
      await controller.command(SpeechAction.resume);
      expect(driver.calls.last.text, 'Last.');
      if (stop) {
        await controller.command(SpeechAction.stop);
      } else {
        driver.calls.last.onEnd();
      }
      await pumpEventQueue();
      expect(states.last.phase, SpeechPhase.idle);
      expect(states.last.chapterId, isNull);
      expect(states.last.title, isEmpty);
      expect(states.last.hasPosition, isFalse);
      expect(await controller.seekTo(chapter.id, 0), isFalse);
    }
  });

  test('play and seek resolve blank lines to trimmed UTF-16 ranges', () async {
    const chapter = Narration(
      title: 'Chapter',
      text: 'First  \r\n  \t \u2028  🌲 Second  \u2029\t ',
    );
    final driver = _FakeDriver(voices: sampleVoices);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);
    final states = <SpeechState>[];
    final sub = controller.changes.listen(states.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await controller.play(chapter, offset: chapter.text.indexOf('\t'));
    await pumpEventQueue();
    expect(driver.calls.last.text, '🌲 Second');
    expect(states.last.offset, chapter.text.indexOf('🌲'));

    expect(await controller.seekTo(chapter.id, 'First'.length), isTrue);
    await pumpEventQueue();
    expect(driver.calls.last.text, 'First');
    expect(states.last.offset, 0);

    expect(await controller.seekTo(chapter.id, chapter.text.length), isTrue);
    await pumpEventQueue();
    expect(driver.calls.last.text, '🌲 Second');
    expect(states.last.offset, chapter.text.indexOf('🌲'));
  });

  test('steps through paragraphs, supports pause/resume/next/previous/seek, and ignores stale callbacks', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);

    final states = <SpeechState>[];
    final sub = controller.changes.listen(states.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await controller.play(chapter1);
    await pumpEventQueue();
    expect(driver.calls, hasLength(1));
    expect(driver.calls.last.text, 'First paragraph.');
    expect(states.last.phase, SpeechPhase.speaking);
    expect(states.last.canPrevious, isFalse);
    expect(states.last.canNext, isTrue);
    expect(states.last.progress, closeTo(1 / 3, 1e-6));

    // Pause cancels speech and preserves paragraph position.
    final firstCall = driver.calls.last;
    await controller.command(SpeechAction.pause);
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.paused);
    final cancelsAfterPause = driver.cancelCount;
    expect(cancelsAfterPause, greaterThanOrEqualTo(1));

    // Stale onEnd/onError from the cancelled utterance must be ignored.
    firstCall.onEnd();
    firstCall.onError('stale error');
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.paused);
    expect(driver.calls, hasLength(1));

    // Resume speaks the same paragraph again.
    await controller.command(SpeechAction.resume);
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.speaking);
    expect(driver.calls, hasLength(2));
    expect(driver.calls.last.text, 'First paragraph.');

    // Natural end advances to second paragraph.
    driver.calls.last.onEnd();
    await pumpEventQueue();
    expect(driver.calls, hasLength(3));
    expect(driver.calls.last.text, 'Second paragraph.');
    expect(states.last.canPrevious, isTrue);
    expect(states.last.canNext, isTrue);

    // Next moves to third paragraph.
    await controller.command(SpeechAction.next);
    await pumpEventQueue();
    expect(driver.calls.last.text, 'Third paragraph.');
    expect(states.last.canNext, isFalse);

    // Previous moves back to second paragraph.
    await controller.command(SpeechAction.previous);
    await pumpEventQueue();
    expect(driver.calls.last.text, 'Second paragraph.');

    // Seek jumps directly to third paragraph.
    final thirdOffset = chapter1.text.indexOf('Third');
    expect(await controller.seekTo(chapter1.id, thirdOffset), isTrue);
    await pumpEventQueue();
    expect(driver.calls.last.text, 'Third paragraph.');
    expect(await controller.seekTo('wrong-id', 0), isFalse);

    // Finishing final paragraph returns to idle.
    driver.calls.last.onEnd();
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.idle);
    expect(states.last.offset, isNull);
  });

  test(
    'configure updates rate, pitch, voice, and sleep timer cleanly',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);

      final states = <SpeechState>[];
      final sub = controller.changes.listen(states.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();

      final catalog = await controller.voiceCatalog('');
      expect(catalog.engine, 'browser');
      expect(catalog.engines['browser'], 'Browser Speech');
      expect(catalog.voices, hasLength(2));
      expect(catalog.canInstall, isFalse);

      final selected = catalog.voices.singleWhere((voice) => voice.online);
      await controller.chooseVoice('browser', selected);
      await pumpEventQueue();
      expect(states.last.voice, selected.id);
      expect(states.last.online, isTrue);

      await controller.play(chapter1);
      await pumpEventQueue();
      expect(driver.calls.last.voice.id, selected.id);
      expect(driver.calls.last.rate, 1.0);
      expect(driver.calls.last.pitch, 1.0);

      // Changing rate and pitch restarts active utterance with clamped values.
      await controller.configure(rate: 1.5, pitch: 0.8, minutes: 15);
      await pumpEventQueue();
      expect(driver.calls.last.rate, 1.5);
      expect(driver.calls.last.pitch, 0.8);
      expect(states.last.minutes, 15);
      expect(states.last.sleepDeadline, isNotNull);

      // Clearing sleep timer clears deadline.
      await controller.configure(minutes: 0);
      await pumpEventQueue();
      expect(states.last.minutes, 0);
      expect(states.last.sleepDeadline, isNull);

      await expectLater(
        controller.installVoices('browser'),
        throwsUnsupportedError,
      );
    },
  );

  test('enqueue and switchChapter coordinate cleanly with NarrationSequence', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);

    final sequence = NarrationSequence(
      controller,
      transitions: controller.feed.transitions,
    );
    addTearDown(sequence.disable);

    final states = <SpeechState>[];
    final sub = controller.changes.listen(states.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await controller.play(chapter1);
    await pumpEventQueue();
    await sequence.enable(
      chapter1.id,
      (offset) async => offset == 1 ? chapter2 : null,
      current: states.last,
      selected: chapter1,
    );
    await pumpEventQueue();

    // Advance through chapter 1's 3 paragraphs -> auto-advances into chapter 2.
    driver.calls.last.onEnd();
    driver.calls.last.onEnd();
    driver.calls.last.onEnd();
    await pumpEventQueue();
    expect(states.last.chapterId, chapter2.id);
    expect(driver.calls.last.text, 'Opening of chapter two.');

    // Pause and switchChapter preserves paused phase without auto-speaking.
    await controller.command(SpeechAction.pause);
    await pumpEventQueue();
    final callsBeforeSwitch = driver.calls.length;
    expect(await controller.switchChapter('stale-id', chapter1), isFalse);
    expect(await controller.switchChapter(chapter2.id, chapter1), isTrue);
    await pumpEventQueue();
    expect(states.last.chapterId, chapter1.id);
    expect(states.last.phase, SpeechPhase.paused);
    expect(driver.calls.length, callsBeforeSwitch);
  });

  test('unsupported browser reports a clean failed state on play', () async {
    final driver = _FakeDriver(isSupported: false);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);

    final states = <SpeechState>[];
    final sub = controller.changes.listen(states.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();

    await controller.play(chapter1);
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.failed);
    expect(states.last.error, contains('unavailable'));
    expect(driver.calls, isEmpty);
  });

  test(
    'no local voice never speaks until the exact online choice is approved',
    () async {
      final driver = _FakeDriver(voices: [online]);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final states = <SpeechState>[];
      final sub = controller.changes.listen(states.add);
      addTearDown(sub.cancel);
      final voice = (await controller.voiceCatalog('')).voices.single;
      await controller.play(chapter1);
      await pumpEventQueue();
      expect(states.last.phase, SpeechPhase.failed);
      expect(states.last.error, webVoiceUnavailable);
      expect(driver.calls, isEmpty);
      await expectLater(
        controller.configure(voice: voice.id),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        controller.chooseVoice('other', voice),
        throwsA(isA<Exception>()),
      );
      expect(driver.calls, isEmpty);
      await controller.chooseVoice('browser', voice);
      await controller.play(chapter1);
      expect(driver.calls.single.voice.online, isTrue);
      await controller.configure(voice: '');
      await pumpEventQueue();
      expect(driver.calls, hasLength(1));
      expect(states.last.online, isFalse);
      expect(states.last.phase, SpeechPhase.failed);
    },
  );

  test('a delayed online choice cannot restart a replacement', () async {
    for (final stop in [true, false]) {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final catalog = await controller.voiceCatalog('');
      final voice = catalog.voices.singleWhere((v) => v.online);
      await controller.play(chapter1);
      final ready = Completer<void>();
      driver.ready = ready.future;
      final choosing = expectLater(
        controller.chooseVoice(catalog.engine, voice),
        throwsFormatException,
      );
      if (stop) await controller.command(SpeechAction.stop);
      await controller.play(stop ? chapter1 : chapter2);
      ready.complete();
      await choosing;
      expect(driver.calls, hasLength(2));
      expect(driver.calls.every((call) => !call.voice.online), isTrue);
    }
  });

  test(
    'a changed voice during confirmation cannot accept a stale choice',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final catalog = await controller.voiceCatalog('');
      final voice = catalog.voices.singleWhere((v) => v.online);
      driver.voices = [local];
      await expectLater(
        controller.chooseVoice(catalog.engine, voice),
        throwsA(isA<Exception>()),
      );
      await controller.play(chapter1);
      expect(driver.calls.single.voice.online, isFalse);
    },
  );

  test(
    'a voice becoming remote between paragraphs stops without a fallback',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final states = <SpeechState>[];
      final sub = controller.changes.listen(states.add);
      addTearDown(sub.cancel);
      await controller.play(chapter1);
      final first = driver.calls.single;
      expect(first.voice.online, isFalse);
      driver.voices = const [
        WebVoiceInfo(
          uri: 'en-local',
          name: 'Alex Local',
          tag: 'en-US',
          localService: false,
        ),
        online,
      ];
      first.onEnd();
      first.onEnd();
      await pumpEventQueue();
      expect(driver.calls, hasLength(1));
      expect(states.last.phase, SpeechPhase.failed);
      expect(states.last.error, webVoiceUnavailable);
      driver.voices = sampleVoices;
      await controller.play(chapter1);
      expect(driver.calls.last.text, 'Second paragraph.');
      expect(driver.calls.last.voice.online, isFalse);
    },
  );

  test(
    'resume and rate changes never reuse approval for a different voice',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final catalog = await controller.voiceCatalog('');
      final voice = catalog.voices.singleWhere((v) => v.online);
      await controller.chooseVoice(catalog.engine, voice);
      await controller.play(chapter1);
      await controller.command(SpeechAction.pause);
      driver.voices = [local];
      await controller.command(SpeechAction.resume);
      expect(driver.calls, hasLength(1));
      driver.voices = sampleVoices;
      await controller.play(chapter1);
      expect(driver.calls, hasLength(2));
      driver.voices = [online, online, local];
      await controller.configure(rate: 1.2);
      expect(driver.calls, hasLength(2));
    },
  );

  test(
    'a generic local voice override clears the previous online grant',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final catalog = await controller.voiceCatalog('');
      final offline = catalog.voices.singleWhere((v) => !v.online);
      final cloud = catalog.voices.singleWhere((v) => v.online);
      await controller.chooseVoice(catalog.engine, cloud);
      await controller.configure(voice: offline.id);
      await controller.play(chapter1);
      expect(driver.calls.single.voice.id, offline.id);
      await expectLater(
        controller.configure(voice: cloud.id),
        throwsA(isA<Exception>()),
      );
      expect(driver.calls, hasLength(1));
    },
  );

  for (final pauseOnExit in [true, false]) {
    testWidgets(
      'Back while voices load respects pause on exit ($pauseOnExit)',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        SharedPreferences.setMockInitialValues({});
        final preferences = ListeningPreferences(LocalListeningStore());
        await preferences.load();
        if (!pauseOnExit) await preferences.update(pauseOnExit: false);
        final ready = Completer<void>();
        final driver = _FakeDriver(voices: sampleVoices)..ready = ready.future;
        final controller = WebSpeechController(driver);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('es'),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: const Scaffold(),
          ),
        );
        await tester.pumpAndSettle();
        final caller = tester.element(find.byType(Scaffold));
        final labels = caller.l10n;

        Future<void> open() async {
          unawaited(
            Navigator.of(caller).push<void>(
              MaterialPageRoute(
                builder: (_) => SpeechSheet(
                  chapter: chapter1,
                  repository: controller,
                  preferences: preferences,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await open();
        await tester.tap(expandedTransport(labels.play));
        // Back may arrive before the first preparing frame is drawn.
        await tester.idle();
        expect(controller.feed.latest?.phase, SpeechPhase.preparing);
        expect(driver.loads, 1);
        expect(driver.calls, isEmpty);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(SpeechSheet), findsNothing);
        ready.complete();
        await tester.pumpAndSettle();
        if (pauseOnExit) {
          expect(driver.calls, isEmpty);
          await open();
          await tester.tap(expandedTransport(labels.resume));
          await tester.pumpAndSettle();
        }
        expect(driver.calls.single.text, 'First paragraph.');
        expect(driver.calls.single.voice.online, isFalse);
      },
    );
  }

  test('pause and resume before the voice list arrives preserve the chosen paragraph', () async {
    final ready = Completer<void>();
    final driver = _FakeDriver(voices: sampleVoices)..ready = ready.future;
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);
    final states = <SpeechState>[];
    final sub = controller.changes.listen(states.add);
    addTearDown(sub.cancel);
    await pumpEventQueue();
    final offset = chapter1.text.indexOf('Second');
    final start = controller.play(chapter1, offset: offset);
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.preparing);
    expect(states.last.offset, offset);
    await controller.command(SpeechAction.pause);
    await pumpEventQueue();
    expect(states.last.phase, SpeechPhase.paused);
    final resume = controller.command(SpeechAction.resume);
    await pumpEventQueue();
    expect(driver.calls, isEmpty);
    ready.complete();
    await Future.wait([start, resume]);
    expect(driver.loads, 1);
    expect(driver.calls.single.text, 'Second paragraph.');
    expect(driver.calls.single.voice.online, isFalse);
  });

  test(
    'a stop during delayed enumeration invalidates the first play',
    () async {
      final ready = Completer<void>();
      final driver = _FakeDriver(voices: sampleVoices)..ready = ready.future;
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final sub = controller.changes.listen((_) {});
      addTearDown(sub.cancel);
      await pumpEventQueue();
      final pending = controller.play(chapter1);
      await pumpEventQueue();
      expect(driver.calls, isEmpty);
      expect(driver.loads, 1);
      await controller.command(SpeechAction.stop);
      ready.complete();
      await pending;
      expect(driver.calls, isEmpty);
      await controller.play(chapter1);
      expect(driver.calls.single.voice.online, isFalse);
    },
  );

  test(
    'driver errors stay private and a late end cannot advance playback',
    () async {
      final driver = _FakeDriver(voices: sampleVoices);
      final controller = WebSpeechController(driver);
      addTearDown(controller.dispose);
      final states = <SpeechState>[];
      final sub = controller.changes.listen(states.add);
      addTearDown(sub.cancel);
      await controller.play(chapter1);
      final current = driver.calls.single;
      current.onError('private provider details');
      current.onEnd();
      await pumpEventQueue();
      expect(states.last.phase, SpeechPhase.failed);
      expect(states.last.error, 'speech.unavailable');
      expect(driver.calls, hasLength(1));
    },
  );

  testWidgets('a blocked default offers the localized voice recovery', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final driver = _FakeDriver(voices: [online]);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: AppStrings.localeFor('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        localeListResolutionCallback: AppStrings.resolve,
        home: SpeechSheet(chapter: chapter1, repository: controller),
      ),
    );
    await tester.pumpAndSettle();
    await controller.play(chapter1);
    await tester.pumpAndSettle();
    expect(controller.feed.latest?.error, webVoiceUnavailable);
    final labels = tester.element(find.byType(SpeechSheet)).l10n;
    expect(find.text(labels.voiceChooseFailed), findsOneWidget);
    expect(find.text(webVoiceUnavailable), findsNothing);
    expect(driver.calls, isEmpty);
  });

  test('a refreshed picker retires the previous voice authorization', () async {
    final driver = _FakeDriver(voices: sampleVoices);
    final controller = WebSpeechController(driver);
    addTearDown(controller.dispose);
    final before = await controller.voiceCatalog('');
    final voice = before.voices.singleWhere((v) => v.online);
    await controller.voiceCatalog('');
    await expectLater(
      controller.chooseVoice(before.engine, voice),
      throwsA(isA<Exception>()),
    );
    await controller.play(chapter1);
    expect(driver.calls.single.voice.online, isFalse);
  });
}
