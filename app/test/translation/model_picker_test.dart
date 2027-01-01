import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/translation/domain/translation_service.dart';
import 'package:omnira/features/translation/domain/translation_settings.dart';
import 'package:omnira/features/translation/presentation/editors.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'test_settings_store.dart';

class _Catalog extends TestSettingsStore
    implements TranslationModelCatalog, TranslationConnectionTester {
  final pending = Completer<List<TranslationModel>>();
  final calls = <(TranslationProviderKind, String, String)>[];
  final testCalls = <(TranslationProviderKind, String, String, String?)>[];
  TranslationConnectionCheck nextCheck = const TranslationConnectionCheck(
    ok: true,
    statusCode: 200,
    latencyMs: 120,
  );

  @override
  Future<List<TranslationModel>> models({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
  }) {
    calls.add((provider, endpoint, apiKey));
    return pending.future;
  }

  @override
  Future<TranslationConnectionCheck> testConnection({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
    String? model,
  }) async {
    testCalls.add((provider, endpoint, apiKey, model));
    return nextCheck;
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
      // Search picker opens automatically right after refresh returns results.
      final search = find.byKey(const Key('models-filter'));
      expect(search, findsOneWidget);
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
      // Search button stays available to reopen without another network call.
      await _tap(tester, 'models-search');
      expect(find.byKey(const Key('models-filter')), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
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
    // Dismiss the auto-opened model search picker before refreshing again.
    expect(find.byKey(const Key('models-filter')), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    await _tap(tester, 'models-refresh');
    expect(tester.widget<TextField>(keyField).controller!.text, isEmpty);
    expect(catalog.calls, hasLength(1));
  });

  testWidgets(
    'OpenAI-compatible /v1 base URL prefills form API key and auto-opens model search',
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
      await tester.enterText(find.byKey(const Key('models-filter')), 'luna');
      await tester.pump();
      await tester.tap(find.text('GPT-6 Luna Free'));
      await tester.pumpAndSettle();
      expect(find.text('gpt-6-luna-free'), findsOneWidget);
    },
  );

  testWidgets(
    'Test connection surfaces actionable status codes and clears on edit',
    (tester) async {
      if (kIsWeb) return;
      const provider = TranslationProviderKind.openAiCompatible;
      final catalog = await _open(tester, provider);
      final urlField = find.byKey(const ValueKey('server-url'));
      await tester.ensureVisible(urlField);
      await tester.enterText(urlField, 'https://proxy.example.com/v1');
      final keyField = find.byKey(const ValueKey('server-api-key'));
      await tester.ensureVisible(keyField);
      await tester.enterText(keyField, 'sk-ping');
      await tester.pump();

      for (final (check, snippet) in const [
        (
          TranslationConnectionCheck(ok: true, statusCode: 200, latencyMs: 145),
          'HTTP 200, 145 ms',
        ),
        (
          TranslationConnectionCheck(
            ok: false,
            statusCode: 401,
            issue: TranslationIssue.credentials,
          ),
          'HTTP 401',
        ),
        (
          TranslationConnectionCheck(
            ok: false,
            statusCode: 403,
            issue: TranslationIssue.credentials,
            detail: 'Model requires paid plan',
          ),
          'Model requires paid plan',
        ),
        (
          TranslationConnectionCheck(
            ok: false,
            statusCode: 404,
            issue: TranslationIssue.rejected,
          ),
          'HTTP 404',
        ),
        (
          TranslationConnectionCheck(
            ok: false,
            statusCode: 429,
            issue: TranslationIssue.busy,
          ),
          'HTTP 429',
        ),
        (
          TranslationConnectionCheck(
            ok: false,
            issue: TranslationIssue.timeout,
          ),
          'timed out',
        ),
      ]) {
        catalog.nextCheck = check;
        await _tap(tester, 'models-test');
        await _tap(tester, 'models-confirm');
        expect(find.byKey(const Key('models-test-status')), findsOneWidget);
        expect(find.textContaining(snippet), findsOneWidget);
      }

      expect(catalog.testCalls, hasLength(6));
      expect(catalog.testCalls.first, (
        provider,
        'https://proxy.example.com/v1',
        'sk-ping',
        'manual-model',
      ));

      // Editing the API key clears the stale connection status.
      await tester.ensureVisible(keyField);
      await tester.enterText(keyField, 'sk-updated');
      await tester.pump();
      expect(find.byKey(const Key('models-test-status')), findsNothing);
    },
  );
}
