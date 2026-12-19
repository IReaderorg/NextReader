import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/data/server_synthesis.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

void _check(bool result, String label) {
  if (!result) throw StateError(label);
}

void _reject(Object Function() parse) {
  try {
    parse();
  } on FormatException {
    return;
  }
  throw StateError('Invalid server configuration accepted');
}

void serverAddresses() {
  for (final host in [
    'http://private.example',
    'https://user:password@host',
    'https://example.org?x=secret',
    'https://example.org#frag',
    'https://example.org:123456',
    'http://localhost.evil',
    'file:///root',
    'https://ex ample.org',
    'https://example.org/%2e%2e/',
  ]) {
    _reject(() => SpeechServer.coqui(host));
    _reject(() => TranslationServer.parse(host));
  }
  for (final host in [
    'http://127.0.0.1:5200',
    'http://localhost:5200',
    'http://[::1]:5200',
    'https://tts.example.org',
  ]) {
    final coqui = SpeechServer.coqui(host);
    _check(coqui.service.path == '/api/tts', 'Coqui endpoint');
    _check(
      coqui.service.origin == TranslationServer.parse(host).endpoint.origin,
      'Common origin policy',
    );
  }
  _reject(() => TranslationServer.parse('https://example.org/api/tts'));
  _reject(() => SpeechServer.coqui('https://example.org/translate'));
  _reject(() => SpeechServer.gradio('https://example.org', name: '../bad'));
  for (final params in [
    'bad',
    '[true]',
    '["{text}","{text}"]',
    '[{"data":"{text}"}]',
    '["{text}",[42]]',
  ]) {
    _reject(
      () => SpeechServer.gradio(
        'https://example.org',
        name: 'say',
        parameters: params,
      ),
    );
  }
}

Uint8List waveBytes({int size = 320}) {
  final wav = Uint8List(44 + size);
  final data = ByteData.sublistView(wav);
  void word(int at, int value) => data.setUint16(at, value, Endian.little);
  void long(int at, int value) => data.setUint32(at, value, Endian.little);
  void tag(int at, String s) => wav.setAll(at, ascii.encode(s));
  tag(0, 'RIFF');
  long(4, wav.length - 8);
  tag(8, 'WAVEfmt ');
  long(16, 16);
  word(20, 1);
  word(22, 1);
  long(24, 16000);
  long(28, 32000);
  word(32, 2);
  word(34, 16);
  tag(36, 'data');
  long(40, size);
  return wav;
}

// Validate the transport's hand-off. Real parser acceptance and rejection
// run against the engine in reader_media_cases.dart and the Rust suite.
Future<void> _fixtureWave(Uint8List bytes) async {
  final expected = waveBytes();
  if (bytes.length != expected.length) throw const SynthesisFailure();
  for (var index = 0; index < bytes.length; index++) {
    if (bytes[index] != expected[index]) throw const SynthesisFailure();
  }
}

Future<void> serverProtocols() async {
  const sample = 'A & B 猫';
  var sent = 0;
  final coqui = SpeechServer.coqui(
    'http://localhost:9000/api/tts',
    speaker: 'p3',
    language: 'ja',
  );
  final speech = ServerSynthesis(
    validate: _fixtureWave,
    createClient: () => MockClient((request) async {
      sent++;
      _check(
        request.method == 'POST' &&
            request.url.toString() == 'http://127.0.0.1:9000/api/tts',
        'Coqui POST',
      );
      _check(
        request.bodyFields['text'] == sample &&
            request.bodyFields['speaker_id'] == 'p3' &&
            request.bodyFields['language_id'] == 'ja',
        'Coqui fields',
      );
      _check(!request.followRedirects, 'no redirects');
      return http.Response.bytes(waveBytes(), 200);
    }),
  );
  _check(sent == 0, 'nothing sent on setup');
  _check(
    (await speech.render(coqui, sample)).length == 364 && sent == 1,
    'Coqui waveform',
  );

  for (final old in [true, false]) {
    final gradio = SpeechServer.gradio(
      'https://speech.example.org',
      name: '/say',
      parameters: '[null, "{text}", 2, "en", false]',
      output: 1,
      legacy: old,
    );
    final api = old ? '' : '/gradio_api';
    sent = 0;
    final speech = ServerSynthesis(
      validate: _fixtureWave,
      createClient: () => MockClient((r) async {
        _check(
          !r.followRedirects &&
              r.url.origin == gradio.service.origin &&
              r.url.query.isEmpty,
          'trusted destination',
        );
        switch (sent++) {
          case 0:
            _check(
              r.method == 'POST' && r.url.path == '$api/call/say',
              'Gradio endpoint',
            );
            _check(
              r.body ==
                  jsonEncode({
                    'data': [null, sample, 2, 'en', false],
                  }),
              'Gradio parameters',
            );
            return http.Response('{"event_id":"abc-1"}', 200);
          case 1:
            _check(
              r.method == 'GET' && r.url.path == '$api/call/say/abc-1',
              'Gradio event',
            );
            return http.Response(
              'event: heartbeat\r\ndata: null\r\n\r\nevent: complete\r\ndata: ["ok",{"path":"/tmp/sound.wav"}]\r\n\r\n',
              200,
            );
          default:
            _check(
              r.method == 'GET' && r.url.path == '$api/file=/tmp/sound.wav',
              'Audio-only same-origin file',
            );
            return http.Response.bytes(waveBytes(), 200);
        }
      }),
    );
    _check(
      (await speech.render(gradio, sample)).length == 364 && sent == 3,
      'Gradio response',
    );
  }
}

Future<void> _blocked(Future<Uint8List> task) async {
  try {
    await task;
  } on SynthesisFailure catch (e) {
    _check(
      !e.toString().contains('private'),
      'server-provided error or content leaked',
    );
    return;
  }
  throw StateError('Expected failed speech request');
}

Future<void> blockedSpeech() async {
  final server = SpeechServer.coqui('https://example.org');
  for (final response in [
    http.Response('private non-wave data', 200),
    http.Response.bytes(Uint8List(6 * 1024 * 1024 + 1), 200),
    http.Response('private text', 403),
    http.Response(
      'redirect',
      302,
      headers: {'location': 'https://different.example'},
    ),
  ]) {
    await _blocked(
      ServerSynthesis(
        validate: _fixtureWave,
        createClient: () => MockClient((r) async => response),
      ).render(server, 'private'),
    );
  }
  final entered = Completer<void>();
  final validating = Completer<void>();
  final checking = ServerSynthesis(
    createClient: () =>
        MockClient((_) async => http.Response.bytes(waveBytes(), 200)),
    validate: (_) async {
      entered.complete();
      await validating.future;
    },
  );
  final check = checking.render(server, 'private');
  await entered.future;
  checking.cancel();
  await _blocked(check.timeout(const Duration(seconds: 1)));
  validating.complete();

  final gradio = SpeechServer.gradio('https://example.org', name: 'speak');
  for (final id in [
    '../secret',
    'https://example.org',
    'id?query=1',
    'a' * 129,
  ]) {
    var calls = 0;
    final speech = ServerSynthesis(
      validate: _fixtureWave,
      createClient: () => MockClient((r) async {
        calls++;
        return http.Response(jsonEncode({'event_id': id}), 200);
      }),
    );
    await _blocked(speech.render(gradio, 'private'));
    _check(calls == 1, 'untrusted event ID must never produce a poll');
  }
  final response = Completer<http.Response>();
  final started = Completer<void>();
  var calls = 0;
  final interrupted = ServerSynthesis(
    validate: _fixtureWave,
    createClient: () => MockClient((r) async {
      calls++;
      started.complete();
      return response.future;
    }),
  );
  final firstRequest = interrupted.render(gradio, 'private');
  await started.future;
  interrupted.cancel();
  response.complete(http.Response('{"event_id":"safe"}', 200));
  await _blocked(firstRequest);
  await Future<void>.delayed(Duration.zero);
  _check(calls == 1, 'cancelled job must never poll or download');
  for (final url in [
    'https://different.example/gradio_api/file=x',
    'https://example.org:8080/gradio_api/file=x',
    'https://example.org/private',
    'https://evil@example.org/gradio_api/file=/tmp/test.wav',
    '/gradio_api/file=abc?token=private',
    '/gradio_api/file=/tmp/../danger.wav',
  ]) {
    var calls = 0;
    final rejected = ServerSynthesis(
      validate: _fixtureWave,
      createClient: () => MockClient((r) async {
        if (calls++ == 0) return http.Response('{"event_id":"abc"}', 200);
        return http.Response(
          'event: complete\ndata: [{"url":"$url"}]\n\n',
          200,
        );
      }),
    );
    await _blocked(rejected.render(gradio, 'private'));
    _check(calls == 2, 'must not follow untrusted output');
  }
  var sent = 0;
  final pending = Completer<http.Response>();
  final speech = ServerSynthesis(
    validate: _fixtureWave,
    createClient: () => MockClient((r) {
      sent++;
      return pending.future;
    }),
  );
  await _blocked(speech.render(server, ' '));
  await _blocked(speech.render(server, 'X' * 321));
  _check(sent == 0, 'blank and oversized requests blocked before sending');
  final waiting = speech.render(server, 'private');
  speech.cancel();
  await _blocked(waiting.timeout(const Duration(seconds: 1)));
  final timeout = ServerSynthesis(
    validate: _fixtureWave,
    timeout: const Duration(milliseconds: 5),
    createClient: () => MockClient((r) => pending.future),
  );
  await _blocked(timeout.render(server, 'private'));
  pending.complete(http.Response.bytes(waveBytes(), 200));
}

Future<void> main() async {
  serverAddresses();
  await serverProtocols();
  await blockedSpeech().timeout(const Duration(seconds: 3));
}
