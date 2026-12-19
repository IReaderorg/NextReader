import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/translation/data/translation_providers.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/translation_sheet.dart';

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
  test(
    'OpenAI-compatible and DeepL providers format requests and parse responses',
    () async {
      final openAiServer = TranslationServer.parse(
        'https://api.openai.com',
        provider: TranslationProviderKind.openAiCompatible,
        model: 'gpt-4o-mini',
        prompt: 'Keep tone literary.',
        source: 'ja',
        target: 'en',
      );
      expect(openAiServer.endpoint.path, '/v1/chat/completions');

      expect(
        () => TranslationServer.parse(
          'https://api.openai.com',
          provider: TranslationProviderKind.openAiCompatible,
        ),
        throwsFormatException,
      );

      final multi = MultiTranslationProvider(
        createClient: () => MockClient((request) async {
          if (request.url.path == '/v1/chat/completions') {
            expect(request.followRedirects, isFalse);
            expect(request.headers['authorization'], 'Bearer sk-test');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['model'], 'gpt-4o-mini');
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'content': '```json\n["Hello world", "Second line"]\n```',
                    },
                  },
                ],
              }),
              200,
            );
          }
          if (request.url.path == '/v2/translate') {
            expect(request.followRedirects, isFalse);
            expect(request.headers['authorization'], 'DeepL-Auth-Key dl-key');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['target_lang'], 'EN');
            expect(body['source_lang'], 'DE');
            return http.Response(
              jsonEncode({
                'translations': [
                  {'text': 'Good morning'},
                ],
              }),
              200,
            );
          }
          throw StateError('Unexpected path ${request.url}');
        }),
      );

      final openAiOut = await multi.translate(
        server: openAiServer,
        texts: const ['こんにちは世界', '二行目'],
        apiKey: 'sk-test',
        cancellation: Cancellation(),
      );
      expect(openAiOut, ['Hello world', 'Second line']);

      final deepLServer = TranslationServer.parse(
        'https://api-free.deepl.com',
        provider: TranslationProviderKind.deepL,
        source: 'de',
        target: 'en',
      );
      expect(deepLServer.endpoint.path, '/v2/translate');
      final deepLOut = await multi.translate(
        server: deepLServer,
        texts: const ['Guten Morgen'],
        apiKey: 'dl-key',
        cancellation: Cancellation(),
      );
      expect(deepLOut, ['Good morning']);
    },
  );

  test('SettingsStore round-trips provider, model, prompt, and regex content filters', () async {
    final store = await openRuleStore();
    await store.setServer(
      TranslationServer.parse(
        'https://api.deepseek.com',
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

  testWidgets(
    'BatchTranslationSheet requests explicit consent before queueing',
    (tester) async {
      final repo = TestSettingsStore(
        TranslationSettings(
          ReadingRules(const []),
          TranslationServer.parse(
            'http://127.0.0.1:5000',
            provider: TranslationProviderKind.openAiCompatible,
            model: 'llama3',
            source: 'auto',
            target: 'en',
          ),
        ),
      );
      ({bool useGlossary, String apiKey})? approved;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  approved =
                      await showModalBottomSheet<
                        ({bool useGlossary, String apiKey})
                      >(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => BatchTranslationSheet(
                          repository: repo,
                          bookId: 1,
                          chapterCount: 3,
                        ),
                      );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Queue translation'), findsOneWidget);
      expect(find.textContaining('OpenAI-compatible'), findsOneWidget);
      expect(find.text('Queue 3 chapters'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'temp-key');
      await tester.tap(find.text('Queue 3 chapters'));
      await tester.pumpAndSettle();

      expect(approved, isNotNull);
      expect(approved!.apiKey, 'temp-key');
      expect(approved!.useGlossary, isTrue);
    },
  );
}
