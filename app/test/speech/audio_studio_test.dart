import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/data/audio_studio_store.dart';
import 'package:nextreader/features/speech/data/server_synthesis.dart';
import 'package:nextreader/features/speech/domain/audio_studio.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/presentation/audio_studio_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _sampleWav({int sampleRate = 24000, int samples = 2400}) {
  final dataSize = samples * 2;
  final bytes = ByteData(44 + dataSize);
  void ascii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      bytes.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  bytes.setUint32(4, 36 + dataSize, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little); // PCM
  bytes.setUint16(22, 1, Endian.little); // mono
  bytes.setUint32(24, sampleRate, Endian.little);
  bytes.setUint32(28, sampleRate * 2, Endian.little); // byteRate
  bytes.setUint16(32, 2, Endian.little); // blockAlign
  bytes.setUint16(34, 16, Endian.little); // bitsPerSample
  ascii(36, 'data');
  bytes.setUint32(40, dataSize, Endian.little);
  return bytes.buffer.asUint8List();
}

final class _FakeSynthesis implements SpeechSynthesis {
  final calls = <(SpeechServer, String)>[];

  @override
  Future<Uint8List> render(SpeechServer server, String passage) async {
    calls.add((server, passage));
    return _sampleWav(sampleRate: 24000, samples: 12000);
  }

  @override
  void cancel() {}
}

void main() {
  test('SpeechServer.piper and SpeechServer.openai validate inputs and synthesize WAV', () async {
    final seen = <(Uri, Map<String, Object?>)>[];
    final wav = _sampleWav(sampleRate: 22050, samples: 2205);
    final synthesis = ServerSynthesis(
      validate: (bytes) async => expect(bytes, orderedEquals(wav)),
      createClient: () => MockClient((request) async {
        seen.add((
          request.url,
          jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, Object?>,
        ));
        return http.Response.bytes(wav, 200);
      }),
    );

    final piper = SpeechServer.piper(
      'http://127.0.0.1:5000',
      voice: 'en_US-lessac-medium',
    );
    final piperAudio = await synthesis.render(piper, 'Hello from Piper.');
    expect(piperAudio.length, wav.length);
    expect(seen.last.$1.toString(), 'http://127.0.0.1:5000/');
    expect(seen.last.$2, {
      'text': 'Hello from Piper.',
      'voice': 'en_US-lessac-medium',
    });

    final openai = SpeechServer.openai(
      'http://127.0.0.1:8880',
      model: 'kokoro',
      voice: 'af_heart',
      speed: 1.15,
    );
    final openaiAudio = await synthesis.render(openai, 'Hello from Kokoro.');
    expect(openaiAudio.length, wav.length);
    expect(seen.last.$1.toString(), 'http://127.0.0.1:8880/v1/audio/speech');
    expect(seen.last.$2, {
      'model': 'kokoro',
      'input': 'Hello from Kokoro.',
      'voice': 'af_heart',
      'response_format': 'wav',
      'speed': 1.15,
    });

    final meta = WaveMetadata.parse(openaiAudio);
    expect(meta, isNotNull);
    expect(meta!.sampleRate, 22050);
    expect(meta.channels, 1);
    expect(meta.bitsPerSample, 16);
    expect(meta.durationSeconds, closeTo(0.1, 0.01));

    expect(
      () => SpeechServer.openai('http://127.0.0.1:8880', speed: 9.0),
      throwsFormatException,
    );
  });

  test(
    'SharedPreferencesAudioStudioStore persists profiles and active ID',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesAudioStudioStore(prefs);

      const profile = AudioEngineProfile(
        id: 'kokoro-1',
        name: 'Kokoro Studio',
        kind: ServerKind.openai,
        address: 'http://127.0.0.1:8880',
        model: 'kokoro',
        speaker: 'af_bella',
        speed: 1.1,
      );
      await store.saveProfile(profile);
      await store.setActiveProfileId(profile.id);

      final reopened = SharedPreferencesAudioStudioStore(prefs);
      final loaded = await reopened.loadProfiles();
      expect(loaded.length, 1);
      expect(loaded.first.name, 'Kokoro Studio');
      expect(loaded.first.kind, ServerKind.openai);
      expect(await reopened.activeProfileId(), 'kokoro-1');

      await reopened.deleteProfile('kokoro-1');
      expect(await reopened.loadProfiles(), isEmpty);
      expect(await reopened.activeProfileId(), isNull);
    },
  );

  testWidgets(
    'AudioStudioPage adds, activates, and tests a Kokoro/OpenAI profile',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesAudioStudioStore(prefs);
      final synth = _FakeSynthesis();
      SpeechServer? activeServer;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: AudioStudioPage(
            store: store,
            synthesis: synth,
            onServerSelected: (s) => activeServer = s,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Audio Studio'), findsOneWidget);
      await tester.tap(find.text('Add neural engine'));
      await tester.pumpAndSettle();

      expect(find.text('Add neural TTS engine'), findsOneWidget);
      await tester.ensureVisible(find.text('Save engine'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save engine'));
      await tester.pumpAndSettle();

      expect(find.text('Kokoro Local'), findsOneWidget);
      await tester.tap(find.text('Kokoro Local'));
      await tester.pumpAndSettle();

      expect(activeServer, isNotNull);
      expect(activeServer!.kind, ServerKind.openai);

      await tester.ensureVisible(find.text('Test synthesis'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test synthesis'));
      await tester.pumpAndSettle();

      expect(synth.calls.length, 1);
      expect(find.textContaining('24000 Hz'), findsOneWidget);
      expect(find.textContaining('0.50s'), findsOneWidget);
    },
  );
}
