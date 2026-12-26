import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/reader_translation_controls.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'test_settings_store.dart';

const _gemini = TranslationServer(
  'https://generativelanguage.googleapis.com/v1beta/models/stored:generateContent',
  provider: TranslationProviderKind.gemini,
  source: 'en',
  target: 'fa',
  model: 'stored',
  prompt: 'Keep my instructions',
  tuning: TranslationTuning(paragraphs: 3),
);

class _Store extends TestSettingsStore implements TranslationModelCatalog {
  _Store(TranslationServer? server)
    : super(
        TranslationSettings(
          ReadingRules(const []),
          server,
          savedModels: {
            TranslationProviderKind.gemini: SavedTranslationModel(
              _gemini.endpoint,
              _gemini.model,
            ),
          },
        ),
      );

  final revision = ValueNotifier<int>(0);
  int loads = 0;
  int catalogs = 0;
  final writes = <TranslationServer?>[];
  bool reject = false;

  @override
  Future<TranslationSettings> load() async {
    loads++;
    return settings;
  }

  @override
  Future<List<TranslationModel>> models({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
  }) async {
    catalogs++;
    return const [];
  }

  @override
  Future<void> setServer(TranslationServer? server) async {
    if (reject) throw const RuleFailure(RuleIssue.invalid);
    writes.add(server);
    settings = TranslationSettings(
      ReadingRules(const [], revision: settings.rules.revision + 1),
      server,
      savedModels: settings.savedModels,
    );
    revision.value++;
  }
}

Future<AppStrings> _open(WidgetTester tester, _Store store) async {
  addTearDown(store.revision.dispose);
  await tester.pumpWidget(
    MaterialApp(
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      locale: const Locale('es'),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ReaderTranslationControls(
            repository: store,
            changes: store.revision,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(ReaderTranslationControls)).l10n;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'reader language changes retain model, prompt and tuning without fetching a catalog',
    (tester) async {
      final store = _Store(_gemini);
      final s = await _open(tester, store);
      expect(store.loads, 1);
      expect(find.text(s.languageName('fa')), findsOneWidget);
      expect(find.text(_gemini.model), findsOneWidget);
      await _tap(tester, find.byKey(const Key('reader-translation-origin')));
      await tester.enterText(find.byType(TextField), s.languageName('fr'));
      await tester.pumpAndSettle();
      await _tap(tester, find.widgetWithText(ListTile, s.languageName('fr')));
      final saved = store.writes.single!;
      expect(saved.endpoint, TranslationProviderKind.gemini.address);
      expect(saved.source, 'fr');
      expect(saved.target, 'fa');
      expect(saved.model, _gemini.model);
      expect(saved.prompt, _gemini.prompt);
      expect(saved.tuning?.paragraphs, 3);
      expect(store.loads, 2);
      expect(store.catalogs, 0);
    },
  );

  testWidgets(
    'a saved provider preset never writes on cancel and never inherits a prompt',
    (tester) async {
      const current = TranslationServer(
        'http://127.0.0.1:11434/api/chat',
        provider: TranslationProviderKind.ollama,
        model: 'local',
        prompt: 'Only use offline',
        source: 'en',
        target: 'fa',
      );
      final store = _Store(current);
      final s = await _open(tester, store);
      await _tap(tester, find.byKey(const Key('reader-translation-provider')));
      await tester.enterText(find.byType(TextField), s.providerGemini);
      await tester.pumpAndSettle();
      await _tap(tester, find.widgetWithText(ListTile, s.providerGemini));
      String field(String key) =>
          tester.widget<TextField>(find.byKey(Key(key))).controller!.text;
      expect(field('server-url'), TranslationProviderKind.gemini.address);
      expect(field('server-model'), _gemini.model);
      expect(field('server-prompt'), isEmpty);
      await _tap(tester, find.text(s.cancel));
      expect(store.writes, isEmpty);
      expect(store.settings.server, same(current));
      expect(store.catalogs, 0);
      expect(store.loads, 1);
    },
  );

  testWidgets(
    'custom codes keep the editor open on rejection and rebuild the Helsinki path',
    (tester) async {
      const server = TranslationServer(
        'https://api-inference.huggingface.co/models/Helsinki-NLP/opus-mt-en-fa',
        provider: TranslationProviderKind.huggingFace,
        source: 'en',
        target: 'fa',
      );
      final store = _Store(server)..reject = true;
      final s = await _open(tester, store);
      await _tap(tester, find.byKey(const Key('reader-translation-origin')));
      expect(find.text(s.autoDetect), findsNothing);
      await _tap(tester, find.text(s.readerTranslationCustom));
      final field = find.byKey(const Key('reader-language-code'));
      await tester.enterText(field, 'xx');
      await _tap(tester, find.text(s.save));
      expect(find.text(s.readingRuleServerInvalid), findsOneWidget);
      expect(store.settings.server, same(server));
      store.reject = false;
      await tester.enterText(field, 'nl');
      await _tap(tester, find.text(s.save));
      expect(
        store.writes.single!.endpoint,
        TranslationProviderKind.huggingFace.address,
      );
      expect(store.writes.single!.source, 'nl');
      expect(store.writes.single!.target, 'fa');
    },
  );

  testWidgets('another reader changing preferences invalidates an open draft', (
    tester,
  ) async {
    final store = _Store(_gemini);
    final s = await _open(tester, store);
    await _tap(tester, find.byKey(const Key('reader-translation-engine')));
    store.revision.value++;
    await tester.pumpAndSettle();
    await _tap(tester, find.text(s.save));
    expect(find.text(s.readingRuleServerConflict), findsOneWidget);
    expect(store.writes, isEmpty);
  });
}
