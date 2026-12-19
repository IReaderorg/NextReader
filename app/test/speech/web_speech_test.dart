import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/data/web_speech_controller.dart';
import 'package:nextreader/features/speech/domain/narration_sequence.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/voices.dart';

typedef _SpokenCall = ({
  String text,
  double rate,
  double pitch,
  String? voiceId,
  void Function() onStart,
  void Function() onEnd,
  void Function(String error) onError,
});

final class _FakeDriver implements WebSpeechDriver {
  _FakeDriver({this.isSupported = true, this.voices = const []});

  @override
  final bool isSupported;

  final List<DeviceVoice> voices;
  final calls = <_SpokenCall>[];
  int cancelCount = 0;

  @override
  Future<List<DeviceVoice>> listVoices() async => voices;

  @override
  void speak({
    required String text,
    required double rate,
    required double pitch,
    String? voiceId,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String error) onError,
  }) {
    calls.add((
      text: text,
      rate: rate,
      pitch: pitch,
      voiceId: voiceId,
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
  const sampleVoices = [
    DeviceVoice(
      id: 'en-local',
      name: 'Alex Local',
      language: 'en-US',
      tag: 'en-US',
      online: false,
      installed: true,
    ),
    DeviceVoice(
      id: 'en-cloud',
      name: 'Aria Online',
      language: 'en-US',
      tag: 'en-US',
      online: true,
      installed: true,
    ),
  ];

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

      await controller.chooseVoice('browser', sampleVoices[1]);
      await pumpEventQueue();
      expect(states.last.voice, 'en-cloud');
      expect(states.last.online, isTrue);

      await controller.play(chapter1);
      await pumpEventQueue();
      expect(driver.calls.last.voiceId, 'en-cloud');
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
}
