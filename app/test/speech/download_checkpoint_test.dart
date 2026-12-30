import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/speech/domain/speech_server.dart';

void main() {
  test('a paused audio download resumes only at the next clip', () async {
    final control = SpeechDownloadControl();
    final sent = <int>[];
    Future<void> run() async {
      for (var clip = 1; clip <= 3; clip++) {
        await control.checkpoint();
        sent.add(clip);
        if (clip == 1) expect(control.pause(), isTrue);
      }
    }

    final task = run();
    await Future<void>.delayed(Duration.zero);
    expect(sent, [1]);
    expect(control.pause(), isFalse);
    expect(control.resume(), isTrue);
    expect(control.resume(), isFalse);
    await task;
    expect(sent, [1, 2, 3]);
  });

  test('cancel revokes a pending resume before another request', () async {
    final control = SpeechDownloadControl()..pause();
    final blocked = control.checkpoint();
    control.resume();
    control.pause();
    control.cancel();
    final cancelled = isA<SynthesisFailure>().having(
      (error) => error.issue,
      'issue',
      SpeechIssue.cancelled,
    );
    await expectLater(blocked, throwsA(cancelled));
    expect(control.resume(), isFalse);
    expect(control.pause(), isFalse);
    await expectLater(control.checkpoint(), throwsA(cancelled));
  });
}
