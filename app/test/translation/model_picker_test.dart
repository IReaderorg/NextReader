import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/translation/domain/translation_settings.dart';
import 'package:omnira/features/translation/presentation/editors.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'test_settings_store.dart';

class _Catalog extends TestSettingsStore implements TranslationModelCatalog {
  final pending = Completer<List<TranslationModel>>();
  final calls = <(TranslationProviderKind, String, String)>[];

  @override
  Future<List<TranslationModel>> models({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
  }) {
    calls.add((provider, endpoint, apiKey));
    return pending.future;
  }
}

Future<_Catalog> _open(
  WidgetTester tester,
  TranslationProviderKind provider,
) async {
  final store = _Catalog();
  await tester.pumpWidget(
    MaterialApp(
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      home: Scaffold(
        body: TranslationServerEditor(
          repository: store,
          server: TranslationServer(
            provider.address,
            provider: provider,
            model: 'manual-model',
            prompt: 'Keep my prompt',
          ),
          onConflict: () async {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(store.calls, isEmpty);
  return store;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final button = find.byKey(Key(key));
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'refresh needs approval and search fills only the editable model',
    (tester) async {
      const provider = TranslationProviderKind.ollama;
      final catalog = await _open(tester, provider);
      await _tap(tester, 'models-refresh');
      expect(find.byKey(const Key('models-api-key')), findsNothing);
      expect(find.text(provider.address), findsWidgets);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(catalog.calls, isEmpty);
      catalog.pending.complete(const [
        TranslationModel('alpha', 'First'),
        TranslationModel('beta', 'Second'),
      ]);
      await _tap(tester, 'models-refresh');
      await _tap(tester, 'models-confirm');
      expect(catalog.calls, [(provider, provider.address, '')]);
      expect(find.text('manual-model'), findsOneWidget);
      await _tap(tester, 'models-search');
      final search = find.byKey(const Key('models-filter'));
      await tester.enterText(search, 'BEta');
      await tester.pump();
      expect(find.text('First'), findsNothing);
      await tester.enterText(search, 'sec');
      await tester.pump();
      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      expect(find.text('beta'), findsOneWidget);
      expect(find.text('Keep my prompt'), findsOneWidget);
      expect(find.text(provider.address), findsWidgets);
      expect(catalog.settings.server, isNull);
      expect(catalog.calls, hasLength(1));
    },
  );

  testWidgets('a changed server drops the previous in-flight model list', (
    tester,
  ) async {
    final catalog = await _open(tester, TranslationProviderKind.ollama);
    await _tap(tester, 'models-refresh');
    await tester.tap(find.byKey(const Key('models-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(catalog.calls, hasLength(1));
    final url = find.byKey(const Key('server-url'));
    await tester.ensureVisible(url);
    await tester.enterText(url, 'http://127.0.0.1:11435');
    await tester.pump();
    catalog.pending.complete(const [TranslationModel('stale', 'Old model')]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('models-search')), findsNothing);
    expect(find.text('manual-model'), findsOneWidget);
  });

  testWidgets('Gemini requests a new key for each approval', (tester) async {
    const provider = TranslationProviderKind.gemini;
    final catalog = await _open(tester, provider);
    if (kIsWeb) {
      expect(find.byKey(const Key('models-refresh')), findsNothing);
      expect(find.byKey(const Key('models-api-key')), findsNothing);
      expect(find.text('manual-model'), findsOneWidget);
      return;
    }
    catalog.pending.complete(const [TranslationModel('id', 'Example')]);
    await _tap(tester, 'models-refresh');
    final keyField = find.byKey(const Key('models-api-key'));
    expect(tester.widget<TextField>(keyField).obscureText, isTrue);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('models-confirm')))
          .onPressed,
      isNull,
    );
    await tester.enterText(keyField, 'synthetic');
    await _tap(tester, 'models-confirm');
    expect(catalog.calls, [(provider, provider.address, 'synthetic')]);
    await _tap(tester, 'models-refresh');
    expect(tester.widget<TextField>(keyField).controller!.text, isEmpty);
    expect(catalog.calls, hasLength(1));
  });

  testWidgets(
    'OpenAI-compatible /v1 base URL prefills form API key and enables model search',
    (tester) async {
      if (kIsWeb) return;
      const provider = TranslationProviderKind.openAiCompatible;
      final catalog = await _open(tester, provider);
      final urlField = find.byKey(const ValueKey('server-url'));
      await tester.ensureVisible(urlField);
      await tester.enterText(urlField, 'https://proxy.example.com/api/v1');
      final keyField = find.byKey(const ValueKey('server-api-key'));
      await tester.ensureVisible(keyField);
      await tester.enterText(keyField, 'sk-luna-test');
      await tester.pump();

      catalog.pending.complete(const [
        TranslationModel('gpt-6-luna-free', 'GPT-6 Luna Free'),
      ]);
      await _tap(tester, 'models-refresh');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('models-api-key')))
            .controller!
            .text,
        'sk-luna-test',
      );
      await _tap(tester, 'models-confirm');
      expect(catalog.calls, [
        (provider, 'https://proxy.example.com/api/v1', 'sk-luna-test'),
      ]);
      await _tap(tester, 'models-search');
      await tester.enterText(find.byKey(const Key('models-filter')), 'luna');
      await tester.pump();
      await tester.tap(find.text('GPT-6 Luna Free'));
      await tester.pumpAndSettle();
      expect(find.text('gpt-6-luna-free'), findsOneWidget);
    },
  );
}
