import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/data/web_speech_voices.dart';

void main() {
  const local = WebVoiceInfo(
    uri: 'alpha',
    name: 'Alex',
    tag: 'en-US',
    localService: true,
  );
  const remote = WebVoiceInfo(
    uri: 'cloud',
    name: 'alpha',
    tag: 'en-US',
    localService: false,
    preferred: true,
  );
  const unknown = WebVoiceInfo(
    uri: 'offline-claimed',
    name: 'Unknown',
    tag: 'en-US',
    localService: null,
    preferred: true,
  );

  test('empty, unknown and network-only lists expose no local default', () {
    for (final voices in [
      <WebVoiceInfo>[],
      [unknown],
      [remote],
      [unknown, remote],
    ]) {
      final result = WebSpeechVoices(voices);
      expect(result.localDefault, isNull);
      expect(result.voices.any((voice) => !voice.online), isFalse);
    }
    expect(WebSpeechVoices([unknown]).voices, isEmpty);
  });

  test(
    'a name collision cannot steal a URI and a cloud default is explicit',
    () {
      final catalog = WebSpeechVoices([remote, local]);
      final selected = catalog.localDefault!;
      expect(selected.label, 'Alex');
      expect(catalog.indexOf(selected), 1);
      expect(catalog.indexOf(catalog.voices.singleWhere((v) => v.online)), 0);
      expect(WebSpeechVoices([remote]).indexOf(selected), isNull);
      const nameOnly = WebVoiceInfo(
        uri: '',
        name: 'alpha',
        tag: 'en-US',
        localService: false,
      );
      final replacement = WebSpeechVoices([nameOnly]);
      expect(
        replacement.indexOf(catalog.voices.singleWhere((v) => v.online)),
        isNull,
      );
    },
  );

  test('a known local browser default wins over input and label order', () {
    const preferred = WebVoiceInfo(
      uri: 'beta',
      name: 'Zelda',
      tag: 'en-GB',
      localService: true,
      preferred: true,
    );
    expect(WebSpeechVoices([local, preferred]).localDefault!.label, 'Zelda');
    expect(WebSpeechVoices([unknown, local]).localDefault!.label, 'Alex');
  });

  test(
    'duplicate identifiers stay ambiguous even when one status is unknown',
    () {
      const duplicate = WebVoiceInfo(
        uri: 'alpha',
        name: 'Different',
        tag: 'es',
        localService: null,
      );
      final selected = WebSpeechVoices([local]).localDefault!;
      for (final raw in [
        [local, local],
        [duplicate, local],
        [local, duplicate],
        [local, duplicate, local],
      ]) {
        final current = WebSpeechVoices(raw);
        expect(current.voices, isEmpty);
        expect(current.indexOf(selected), isNull);
      }
    },
  );

  test('same identifier requires the original name, language and status', () {
    final original = WebSpeechVoices([remote]).voices.single;
    for (final current in const [
      WebVoiceInfo(
        uri: 'cloud',
        name: 'alpha',
        tag: 'en-US',
        localService: true,
      ),
      WebVoiceInfo(
        uri: 'cloud',
        name: 'alpha',
        tag: 'en-US',
        localService: null,
      ),
      WebVoiceInfo(uri: 'cloud', name: 'alpha', tag: 'es', localService: false),
      WebVoiceInfo(
        uri: 'cloud',
        name: 'beta',
        tag: 'en-US',
        localService: false,
      ),
    ]) {
      expect(WebSpeechVoices([current]).indexOf(original), isNull);
    }
    expect(WebSpeechVoices([local, remote]).indexOf(original), 1);
  });

  test('a name-only local voice cannot inherit a prior URI identity', () {
    const named = WebVoiceInfo(
      uri: '',
      name: 'Alex',
      tag: 'en-US',
      localService: true,
    );
    final selected = WebSpeechVoices([named]).localDefault!;
    expect(WebSpeechVoices([named]).indexOf(selected), 0);
    expect(WebSpeechVoices([local]).indexOf(selected), isNull);
  });
}
