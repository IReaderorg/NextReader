import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

import 'test_settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'content filters strip literal and regex lines before replacements',
    () async {
      final store = await openRuleStore(
        rules: const [
          TextRule(
            id: '',
            source: 'Read latest chapters at',
            target: '',
            kind: RuleKind.filter,
          ),
          TextRule(
            id: '',
            source: r'^\[TN:.*\]$',
            target: '',
            kind: RuleKind.filter,
            isRegex: true,
          ),
          TextRule(
            id: '',
            source: 'hero',
            target: 'Elena',
            kind: RuleKind.replacement,
          ),
        ],
      );

      const raw =
          'The hero walked in.\n\n'
          'Read latest chapters at spam.example\n\n'
          '[TN: editor note here]\n\n'
          'The hero smiled.';

      final saved = (await store.load()).rules;
      expect(saved.entries, hasLength(3));
      expect(
        await store.prepareText(1, raw, glossary: false),
        'The Elena walked in.\n\nThe Elena smiled.',
      );

      await expectLater(
        store.putRule(
          const TextRule(
            id: '',
            source: '[unclosed',
            target: '',
            kind: RuleKind.filter,
            isRegex: true,
          ),
          revision: saved.revision,
        ),
        throwsA(
          isA<RuleFailure>().having((e) => e.issue, 'issue', RuleIssue.pattern),
        ),
      );
      await expectLater(
        store.putRule(
          const TextRule(
            id: '',
            source: 'watermark',
            target: 'nope',
            kind: RuleKind.filter,
          ),
          revision: saved.revision,
        ),
        throwsA(
          isA<RuleFailure>().having((e) => e.issue, 'issue', RuleIssue.invalid),
        ),
      );
      expect((await store.load()).rules.revision, saved.revision);
    },
  );
  test('SettingsStore round-trips provider, model, prompt, and regex content filters', () async {
    final store = await openRuleStore();
    await store.setServer(
      const TranslationServer(
        'https://translate.example.org',
        provider: TranslationProviderKind.openAiCompatible,
        model: 'deepseek-chat',
        prompt: 'Preserve names.',
        source: 'zh',
        target: 'en',
      ),
    );
    await store.putRule(
      const TextRule(
        id: '',
        source: r'^Visit .+\.com$',
        target: '',
        kind: RuleKind.filter,
        isRegex: true,
      ),
      revision: (await store.load()).rules.revision,
    );

    final reloaded = await store.load();
    expect(reloaded.server?.provider, TranslationProviderKind.openAiCompatible);
    expect(reloaded.server?.model, 'deepseek-chat');
    expect(reloaded.server?.prompt, 'Preserve names.');
    expect(reloaded.rules.entries.single.kind, RuleKind.filter);
    expect(reloaded.rules.entries.single.isRegex, isTrue);
  });
}
