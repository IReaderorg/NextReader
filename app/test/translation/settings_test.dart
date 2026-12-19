import 'dart:io';

import 'package:nextreader/bridge/native_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('server accepts only HTTPS origins or explicit loopback, without credentials', () async {
    final store = await openRuleStore();
    final invalid = throwsA(
      isA<RuleFailure>().having((e) => e.issue, 'issue', RuleIssue.invalid),
    );
    for (final endpoint in [
      'http://example.org',
      'https://ex ample.org',
      'https://example.org/%2e%2e/',
      'https://example.org/api/tts',
      'file:///tmp',
      'https://key:pass@example.org',
      'https://service.test?api_key=hidden',
      'https://service.test#hidden',
      'https://service.test/private/key',
      'http://127.0.0.1.evil',
      'http://localhost.evil',
      'https://service.test:65536',
      'ftp://127.0.0.1',
      'http://[::2]',
      '',
    ]) {
      await expectLater(
        store.setServer(TranslationServer(endpoint)),
        invalid,
        reason: endpoint,
      );
    }
    await expectLater(
      store.setServer(
        const TranslationServer('https://server.test', target: 'auto'),
      ),
      invalid,
    );
    await expectLater(
      store.setServer(
        const TranslationServer(
          'https://server.test',
          provider: TranslationProviderKind.openAiCompatible,
        ),
      ),
      invalid,
    );
    expect((await store.load()).server, isNull);
    for (final entry in {
      'https://example.org/': 'https://example.org/translate',
      'http://127.0.0.1:5000/translate': 'http://127.0.0.1:5000/translate',
      'http://localhost:5000': 'http://127.0.0.1:5000/translate',
      'http://[::1]:5000': 'http://[::1]:5000/translate',
    }.entries) {
      await store.setServer(TranslationServer(entry.key));
      expect((await store.load()).server?.endpoint, entry.value);
    }
  });

  test(
    'a stale write cannot replace newer rules or reopen retired preferences',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'nextreader-rules-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/library.db';
      final library = NativeLibrary(database: path);
      addTearDown(library.releaseIdleConnections);
      int changes = 0;
      final store = SettingsStore(database: path, onChanged: () => changes++);
      final initial = await store.load();
      final second = SettingsStore(database: path);
      await second.load();
      await store.putRule(
        const TextRule(
          id: '',
          source: '齐',
          target: 'Qi',
          kind: RuleKind.glossary,
          type: TermType.character,
          note: 'Protagonist',
        ),
        revision: initial.rules.revision,
      );
      await expectLater(
        second.reset(),
        throwsA(
          isA<RuleFailure>().having(
            (error) => error.issue,
            'issue',
            RuleIssue.stale,
          ),
        ),
      );
      await store.setServer(
        const TranslationServer('https://translate.test', target: 'fr'),
      );
      await library.releaseIdleConnections();
      final restored = await second.load();
      expect(restored.server!.target, 'fr');
      final term = restored.rules.entries.single;
      expect(term.type, TermType.character);
      expect(term.note, 'Protagonist');
      expect(await second.prepareText(33, '齐', glossary: true), 'Qi');
      await second.removeRule(term.id, revision: restored.rules.revision);
      await second.setServer(null);
      final edited = await store.load();
      expect(edited.rules.entries, isEmpty);
      expect(edited.server, isNull);
      expect(changes, 2);
      expect(
        (await SharedPreferences.getInstance()).containsKey(
          'translation.settings.v1',
        ),
        isFalse,
      );
    },
  );
}
