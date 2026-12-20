import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client.dart' as api;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/speech/data/audio_studio_store.dart';
import 'package:nextreader/features/speech/data/server_synthesis.dart';
import 'package:nextreader/features/speech/domain/audio_studio.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';

import '../test/speech/remote_checks.dart' show waveBytes;

void speechServiceTests() {
  testWidgets('native lookup distinguishes stale and duplicate titles', (
    _,
  ) async {
    final directory = await Directory.systemTemp.createTemp('reader-audio-');
    addTearDown(() => directory.delete(recursive: true));
    final db = '${directory.path}/library.db';
    final library = NativeLibrary(database: db);
    addTearDown(library.releaseIdleConnections);
    final book = await library.saveBook('Lake', 'Ada', const [
      (title: 'Same', text: 'First.'),
      (title: 'Same', text: 'Second.'),
      (title: 'Last', text: 'Third.'),
    ]);
    Future<int> matches(int index, String title) => api.speechLegacyMatches(
      db: db,
      bookId: book.id,
      index: index,
      title: title,
    );
    expect(await matches(1, 'Lake · Same'), 2);
    expect(await matches(2, 'Lake · Last'), 1);
    expect(await matches(2, 'Lake · Same'), 0);
  });

  testWidgets(
    'native speech profiles survive reopening and reject competing updates',
    (_) async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-audio-studio-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = '${directory.path}/library.db';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);

      EngineAudioStudioStore open() => EngineAudioStudioStore(database: db);
      final first = open();
      final initial = await first.load();
      final saved = await first.save(
        const AudioEngineProfile(
          id: '',
          name: 'Kokoro Studio',
          server: SpeechServer(
            kind: ServerKind.openai,
            address: 'http://127.0.0.1:8880',
            model: 'kokoro',
            speaker: 'af_bella',
            speed: 1.1,
          ),
        ),
        expectedRevision: initial.revision,
      );
      final id = saved.items.single.id;
      expect(id, isNotEmpty);
      expect(saved.revision, greaterThan(initial.revision));
      final selected = await first.select(id, expectedRevision: saved.revision);
      await expectLater(
        open().delete(id, expectedRevision: saved.revision),
        throwsA(
          isA<SynthesisFailure>()
              .having((error) => error.operation, 'operation', 'delete')
              .having((error) => error.issue, 'issue', SpeechIssue.stale),
        ),
      );
      final latest = await open().load();
      expect(latest.revision, selected.revision);
      expect(
        latest.active?.server.address,
        'http://127.0.0.1:8880/v1/audio/speech',
      );
      expect(latest.active?.name, 'Kokoro Studio');
      expect(latest.active?.server.speed, 1.1);
      expect(latest.active?.server.speaker, 'af_bella');
      final empty = await first.delete(id, expectedRevision: latest.revision);
      expect(empty.items, isEmpty);
      expect(empty.activeId, isNull);
      expect((await open().load()).items, isEmpty);
    },
  );

  testWidgets(
    'a native speech probe returns metadata and render returns verified audio',
    (_) async {
      final endpoint = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => endpoint.close(force: true));
      final audio = waveBytes(size: 3200);
      final seen = <(String, Map<String, dynamic>)>[];
      endpoint.listen((request) async {
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        seen.add((request.uri.path, body));
        request.response.headers.contentType = ContentType('audio', 'wav');
        request.response.add(audio);
        await request.response.close();
      });
      final engine = ServerSynthesis();
      final address = 'http://127.0.0.1:${endpoint.port}';
      final piper = await engine.validate(
        SpeechServer(
          kind: ServerKind.piper,
          address: address,
          speaker: 'en_US-lessac-medium',
        ),
      );
      final kokoro = await engine.validate(
        SpeechServer(
          kind: ServerKind.openai,
          address: address,
          model: 'kokoro',
          speaker: 'af_heart',
          speed: 1.15,
        ),
      );
      expect(seen, isEmpty);
      final metadata = await engine.probe(kokoro, 'Test passage.');
      expect(metadata.durationSeconds, closeTo(0.1, 0.001));
      expect(metadata.sampleRate, 16000);
      expect(metadata.channels, 1);
      expect(metadata.bitsPerSample, 16);
      expect(metadata.bytes, audio.length);
      final bytes = await engine.render(piper, 'Short passage.');
      expect(bytes, orderedEquals(audio));
      expect(seen.first.$1, '/v1/audio/speech');
      expect(seen.first.$2, {
        'model': 'kokoro',
        'input': 'Test passage.',
        'voice': 'af_heart',
        'response_format': 'wav',
        'speed': 1.15,
      });
      expect(seen.last.$1, '/');
      expect(seen.last.$2, {
        'text': 'Short passage.',
        'voice': 'en_US-lessac-medium',
      });
    },
  );

  testWidgets(
    'an in-flight native request stops promptly and a new request can play',
    (_) async {
      final endpoint = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => endpoint.close(force: true));
      final audio = waveBytes();
      final started = Completer<void>();
      endpoint.listen((request) async {
        await request.drain<void>();
        if (!started.isCompleted) {
          started.complete();
          return;
        }
        request.response.headers.contentType = ContentType('audio', 'wav');
        request.response.add(audio);
        await request.response.close();
      });
      final engine = ServerSynthesis();
      final server = await engine.validate(
        SpeechServer(
          kind: ServerKind.coqui,
          address: 'http://127.0.0.1:${endpoint.port}',
        ),
      );
      final stopped = expectLater(
        engine.render(server, 'Stop this.'),
        throwsA(
          isA<SynthesisFailure>().having(
            (error) => error.issue,
            'issue',
            SpeechIssue.cancelled,
          ),
        ),
      );
      await started.future.timeout(const Duration(seconds: 5));
      engine.cancel();
      await stopped.timeout(const Duration(seconds: 5));
      expect(await engine.render(server, 'Play this.'), orderedEquals(audio));
    },
  );
}
