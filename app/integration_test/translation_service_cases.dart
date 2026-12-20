import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/data/translation_service.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_service.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

void translationServiceTests() {
  testWidgets(
    'native adapter runs foreground and queued translation on a local provider',
    (_) async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-translations-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = '${directory.path}/library.db';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      final provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => provider.close(force: true));
      final requests = <Map<String, dynamic>>[];
      provider.listen((request) async {
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        requests.add(body);
        final output = request.response;
        if (request.uri.path != '/translate' || request.method != 'POST') {
          output.statusCode = HttpStatus.badRequest;
        } else if (body['api_key'] != 'accepted') {
          output.statusCode = HttpStatus.unauthorized;
        } else {
          output.headers.contentType = ContentType.json;
          output.write(
            jsonEncode({
              'translatedText': [
                for (final part in body['q'] as List<Object?>) 'FR $part',
              ],
            }),
          );
        }
        await output.close();
      });

      const first = 'Sun.\n\nMoon.';
      final book = await library.saveBook('Voyage', 'Ada', [
        (title: 'I', text: first),
        (title: 'II', text: 'Sky.'),
      ]);
      final settings = SettingsStore(database: db);
      final service = EngineTranslationService(database: db);
      final saved = EngineSavedTranslationRepository(database: db);
      await settings.setServer(
        TranslationServer('http://127.0.0.1:${provider.port}', target: 'fr'),
      );
      final oldRevision = (await settings.load()).rules.revision;
      await settings.putRule(
        const TextRule(
          id: '',
          source: 'Sun',
          target: 'Soleil',
          kind: RuleKind.glossary,
          note: 'Private note',
        ),
        revision: oldRevision,
      );
      final revision = (await settings.load()).rules.revision;

      Future<TranslationTask> finished(String id) async {
        for (var i = 0; i < 250; i++) {
          final task = (await service.state()).tasks.singleWhere(
            (t) => t.id == id,
          );
          if (!task.isActive) return task;
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        fail('Translation did not finish in time');
      }

      Future<TranslationSnapshot> submit(int version) => service.submit(
        bookId: book.id,
        chapterIndices: [0],
        text: first,
        revision: version,
        useGlossary: true,
        apiKey: 'wrong',
      );
      await expectLater(
        submit(oldRevision),
        throwsA(
          isA<TranslationFailure>()
              .having((error) => error.issue, 'issue', TranslationIssue.stale)
              .having((error) => error.operation, 'operation', 'start'),
        ),
      );
      expect(requests, isEmpty);
      final id = (await submit(revision)).submitted.single;
      final failed = await finished(id);
      expect(failed.status, TranslationTaskStatus.failed);
      expect(failed.issue, TranslationIssue.credentials);
      expect(await saved.load(book.id, 0), isNull);
      expect(requests.single, {
        'q': ['Soleil.', 'Moon.'],
        'source': 'auto',
        'target': 'fr',
        'format': 'text',
        'api_key': 'wrong',
      });

      await service.control(
        TranslationAction.retry,
        id: id,
        apiKey: 'accepted',
      );
      final done = await finished(id);
      expect(done.saved, isTrue);
      const translated = 'FR Soleil.\n\nFR Moon.';
      expect(await service.result(id), translated);
      expect((await saved.load(book.id, 0))?.text, translated);
      expect(
        await service.bilingual(first, translated),
        'Sun.\n\nFR Soleil.\n\nMoon.\n\nFR Moon.',
      );
      await service.control(TranslationAction.dismiss, id: id);

      final paused = await service.control(TranslationAction.pause);
      expect(paused.paused, isTrue);
      final next = await service.submit(
        bookId: book.id,
        chapterIndices: [1],
        revision: revision,
        useGlossary: false,
        apiKey: 'accepted',
      );
      expect(next.tasks.single.status, TranslationTaskStatus.queued);
      expect(next.tasks.single.foreground, isFalse);
      expect(requests, hasLength(2));
      await service.control(TranslationAction.resume);
      expect((await finished(next.submitted.single)).saved, isTrue);
      expect((await saved.load(book.id, 1))?.text, 'FR Sky.');
      expect(requests, hasLength(3));
      expect((await service.control(TranslationAction.clear)).tasks, isEmpty);
      expect(await saved.list(bookId: book.id), hasLength(2));
    },
  );
}
