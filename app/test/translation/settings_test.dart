import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('server accepts only HTTPS origins or explicit loopback, without credentials', () {
    for (final endpoint in [
      'http://example.org',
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
      expect(
        () => TranslationServer.parse(endpoint),
        throwsFormatException,
        reason: endpoint,
      );
    }
    expect(
      TranslationServer.parse('https://example.org/').endpoint.toString(),
      'https://example.org/translate',
    );
    expect(
      TranslationServer.parse('http://127.0.0.1:5000/translate').endpoint.port,
      5000,
    );
    expect(TranslationServer.parse('http://[::1]:5000').local, isTrue);
    expect(
      () => TranslationServer.parse('https://server.test', target: 'auto'),
      throwsFormatException,
    );
  });

  test(
    'serialization preserves order and simultaneous edits across restarts',
    () async {
      final store = SettingsStore();
      const first = TextRule(
        id: 'a',
        source: 'a',
        target: 'b',
        kind: RuleKind.replacement,
      );
      const second = TextRule(
        id: 'b',
        source: 'b',
        target: 'c',
        kind: RuleKind.replacement,
      );
      const term = TextRule(
        id: 'x',
        source: '齐',
        target: 'Qi',
        kind: RuleKind.glossary,
        type: TermType.character,
        bookId: 33,
        note: 'Protagonist',
      );
      await Future.wait([
        store.editRules((rules) => rules.put(first)),
        store.editRules((rules) => rules.put(second)),
        store.editRules((rules) => rules.put(term)),
        store.setServer(
          TranslationServer.parse('https://translate.test', target: 'fr'),
        ),
      ]);
      final restored = await SettingsStore().load();
      expect(restored.rules.apply('a', bookId: 33), 'c');
      expect(restored.rules.entries.last.note, 'Protagonist');
      expect(restored.rules.entries.last.bookId, 33);
      expect(restored.server!.target, 'fr');
      await store.editRules((rules) => rules.move('b', -1));
      expect((await store.load()).rules.apply('a', bookId: 33), 'b');
      await store.editRules((rules) => rules.put(first.toggle()).remove('x'));
      await store.setServer(null);
      final edited = await SettingsStore().load();
      expect(edited.server, isNull);
      expect(edited.rules.entries.length, 2);
      expect(edited.rules.apply('a', bookId: 33), 'a');
    },
  );

  test('invalid stored data is never silently replaced', () async {
    SharedPreferences.setMockInitialValues({SettingsStore.key: '{broken'});
    final store = SettingsStore();
    await expectLater(store.load(), throwsFormatException);
    await expectLater(store.setServer(null), throwsFormatException);
    expect(
      (await SharedPreferences.getInstance()).getString(SettingsStore.key),
      '{broken',
    );
    await store.reset();
    expect((await store.load()).rules.entries, isEmpty);
  });
}
