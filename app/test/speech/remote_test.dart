import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/data/server_synthesis.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';

import 'session_checks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Session authorization is bounded to the current book and queue',
    sessionChecks,
  );

  final engine = ServerSynthesis();
  Future<void> rejects(SpeechServer server, SpeechIssue issue) => expectLater(
    engine.validate(server),
    throwsA(
      isA<SynthesisFailure>()
          .having((error) => error.operation, 'operation', 'validate')
          .having((error) => error.issue, 'issue', issue),
    ),
  );
  test(
    'Rust canonicalizes loopback and credential-free HTTPS speech hosts',
    () async {
      for (final address in [
        'http://private.example',
        'https://user:password@host',
        'https://example.org?x=secret',
        'https://example.org#frag',
        'https://example.org:123456',
        'http://localhost.evil',
        'file:///root',
        'https://ex ample.org',
        'https://example.org/%2e%2e/',
        'https://example.org/translate',
      ]) {
        await rejects(
          SpeechServer(kind: ServerKind.coqui, address: address),
          SpeechIssue.endpoint,
        );
      }
      for (final address in [
        'http://127.0.0.1:5200',
        'http://localhost:5200',
        'http://[::1]:5200',
        'https://tts.example.org',
      ]) {
        final result = await engine.validate(
          SpeechServer(kind: ServerKind.coqui, address: address),
        );
        expect(Uri.parse(result.address).path, '/api/tts');
      }
    },
  );

  test(
    'the engine rejects unsafe Gradio methods, nested inputs and speeds',
    () async {
      const address = 'https://tts.example.org';
      await rejects(
        const SpeechServer(
          kind: ServerKind.gradio,
          address: address,
          apiName: '../bad',
        ),
        SpeechIssue.method,
      );
      await rejects(
        const SpeechServer(
          kind: ServerKind.gradio,
          address: address,
          apiName: 'say',
          outputIndex: 32,
        ),
        SpeechIssue.method,
      );
      for (final inputs in [
        'bad',
        '[true]',
        '["{text}","{text}"]',
        '[{"data":"{text}"}]',
        '["{text}",[42]]',
      ]) {
        await rejects(
          SpeechServer(
            kind: ServerKind.gradio,
            address: address,
            apiName: 'say',
            parameters: inputs,
          ),
          SpeechIssue.parameters,
        );
      }
      await rejects(
        const SpeechServer(
          kind: ServerKind.openai,
          address: address,
          model: 'kokoro',
          speaker: 'af_heart',
          speed: 9,
        ),
        SpeechIssue.speed,
      );
    },
  );

  test('oversized UTF-16 passages retain whole characters between playing positions', () async {
    final text = '${'A' * 319}🌊${'B' * 450}';
    final ends = await speechPassageEnds(text);
    expect(ends.last, text.length);
    int prior = 0;
    for (final end in ends) {
      expect(end - prior, inInclusiveRange(1, 320));
      expect(end, isNot(320));
      prior = end;
    }
  });
}
