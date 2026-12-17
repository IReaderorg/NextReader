import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/data/platform_speech.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.nextreader.app/speech');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test(
    'adapter sends each chapter once and issues compact follow-up commands',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const chapter = Narration(title: 'River', text: 'A gentle current');
      final service = PlatformSpeech();
      await service.play(chapter);
      await service.command(SpeechAction.pause);
      await service.configure(rate: 1.25, pitch: .9, minutes: 15);
      expect(calls.map((call) => call.method), ['start', 'pause', 'configure']);
      expect(calls[0].arguments, {
        'id': chapter.id,
        'title': chapter.title,
        'text': chapter.text,
      });
      expect(calls[1].arguments, isNull);
      expect(calls[2].arguments, {'rate': 1.25, 'pitch': .9, 'minutes': 15});
      await service.enqueue('before', chapter);
      await service.enqueue(chapter.id, null);
      expect(calls[3].method, 'enqueue');
      expect(calls[3].arguments, {
        'afterId': 'before',
        'id': chapter.id,
        'title': chapter.title,
        'text': chapter.text,
      });
      expect(calls[4].arguments, {'afterId': chapter.id});
    },
  );

  test('native events preserve progress and reject unknown status values', () {
    final state = PlatformSpeech.decode({
      'phase': 'speaking',
      'id': '1',
      'hasPosition': true,
      'progress': 1.2,
      'rate': 1.25,
      'pitch': .9,
      'minutes': 15,
      'voices': {'custom.en': 'English'},
      'voice': 'custom.en',
    });
    expect(state.phase, SpeechPhase.speaking);
    expect(state.hasPosition, isTrue);
    expect(state.progress, 1);
    expect(state.rate, 1.25);
    expect(state.pitch, .9);
    expect(state.minutes, 15);
    expect(state.voices['custom.en'], 'English');
    expect(state.voice, 'custom.en');
    expect(
      PlatformSpeech.decode({'phase': 'unknown'}).phase,
      SpeechPhase.failed,
    );
  });
}
