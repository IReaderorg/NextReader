import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/translation/data/translation_key_store.dart';
import 'package:omnira/features/translation/domain/reading_rules.dart';
import 'package:omnira/features/translation/domain/translation_keys.dart';
import 'package:omnira/features/translation/domain/translation_settings.dart';
import 'package:omnira/features/translation/presentation/editors.dart';
import 'package:omnira/features/translation/presentation/settings_page.dart';
import 'package:omnira/features/translation/presentation/translation_credentials.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/platform/domain/secure_vault.dart';

class _FakeVault implements SecureVault {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> replace(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _FakeTranslationRepo extends Fake implements TranslationRepository {
  TranslationServer? savedServer;

  @override
  Future<TranslationSettings> load() async =>
      TranslationSettings(ReadingRules(const []), savedServer);

  @override
  Future<void> setServer(TranslationServer? server) async {
    savedServer = server;
  }
}

void main() {
  tearDown(() => TranslationKeys.resetForTesting());

  test(
    'PlatformTranslationKeyStore persists and clears per-provider API keys',
    () async {
      final vault = _FakeVault();
      final store = PlatformTranslationKeyStore(vault: vault);
      TranslationKeys.register(store);

      expect(
        await TranslationKeys.load(TranslationProviderKind.openAi),
        isNull,
      );
      await TranslationKeys.save(
        TranslationProviderKind.openAi,
        '  sk-test-123  ',
      );
      await TranslationKeys.save(
        TranslationProviderKind.gemini,
        'AIza-test-999',
      );

      expect(
        await TranslationKeys.load(TranslationProviderKind.openAi),
        'sk-test-123',
      );
      expect(
        await TranslationKeys.load(TranslationProviderKind.gemini),
        'AIza-test-999',
      );
      expect(vault.values['api_key.openAi'], 'sk-test-123');

      // Google Translate & on-device providers do not store keys.
      await TranslationKeys.save(
        TranslationProviderKind.googleTranslate,
        'ignored',
      );
      expect(
        await TranslationKeys.load(TranslationProviderKind.googleTranslate),
        isNull,
      );

      // Clearing removes from vault and cache.
      await TranslationKeys.save(TranslationProviderKind.openAi, '');
      expect(
        await TranslationKeys.load(TranslationProviderKind.openAi),
        isNull,
      );
      expect(vault.values.containsKey('api_key.openAi'), isFalse);
    },
  );

  testWidgets(
    'TranslationServerEditor shows API key field, saves key, and TranslationCredentials auto-fills it',
    (tester) async {
      final vault = _FakeVault();
      TranslationKeys.register(PlatformTranslationKeyStore(vault: vault));
      final repo = _FakeTranslationRepo();
      final openAiServer = TranslationServer(
        TranslationProviderKind.openAi.address,
        source: 'auto',
        target: 'en',
        provider: TranslationProviderKind.openAi,
        model: 'gpt-4o-mini',
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: TranslationServerEditor(
              repository: repo,
              server: openAiServer,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final apiKeyField = find.byKey(const ValueKey('server-api-key'));
      expect(apiKeyField, findsOneWidget);
      final s = tester.element(apiKeyField).l10n;
      expect(find.text(s.translationSavedKeyHint), findsOneWidget);
      expect(find.text(s.translationKeyHint), findsNothing);
      await tester.enterText(apiKeyField, 'sk-saved-key-42');
      await tester.pump();

      final saveBtn = find.text(s.save);
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(
        await TranslationKeys.load(TranslationProviderKind.openAi),
        'sk-saved-key-42',
      );

      // TranslationCredentials automatically pre-fills the saved key!
      final credCtrl = TextEditingController();
      addTearDown(credCtrl.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: TranslationCredentials(
              server: openAiServer,
              controller: credCtrl,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(credCtrl.text, 'sk-saved-key-42');
    },
  );

  testWidgets(
    'TranslationServerEditor localizes saved API key helper copy in Spanish',
    (tester) async {
      final vault = _FakeVault();
      TranslationKeys.register(PlatformTranslationKeyStore(vault: vault));
      final repo = _FakeTranslationRepo();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: TranslationServerEditor(
              repository: repo,
              server: TranslationServer(
                TranslationProviderKind.openAi.address,
                provider: TranslationProviderKind.openAi,
                model: 'gpt-4o-mini',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester
          .element(find.byKey(const ValueKey('server-api-key')))
          .l10n;
      expect(s.translationSavedKeyHint, contains('bóveda segura'));
      expect(find.text(s.translationSavedKeyHint), findsOneWidget);
    },
  );

  testWidgets(
    'Back after saving translation settings with an API key does not show discard dialog',
    (tester) async {
      final vault = _FakeVault();
      TranslationKeys.register(PlatformTranslationKeyStore(vault: vault));
      final repo = _FakeTranslationRepo()
        ..savedServer = TranslationServer(
          'https://proxy.example.com/v1/chat/completions',
          provider: TranslationProviderKind.openAiCompatible,
          model: 'gpt-6-luna-free',
        );
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: const Scaffold(body: Text('Home')),
        ),
      );

      // 1. Open TranslationSettingsPage, enter API key, tap Save, then press Back.
      final route1 = nav.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => TranslationSettingsPage(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      final keyField = find.byKey(const ValueKey('server-api-key'));
      await tester.ensureVisible(keyField);
      await tester.enterText(keyField, 'sk-saved-123');
      await tester.pump();
      final s = tester.element(keyField).l10n;
      final saveBtn = find.text(s.save);
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await route1;
      expect(find.text(s.providerDiscard), findsNothing);
      expect(find.text('Home'), findsOneWidget);

      // 2. Re-open with saved API key loaded asynchronously; Back must still pop cleanly.
      final route2 = nav.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => TranslationSettingsPage(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(keyField).controller!.text,
        'sk-saved-123',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await route2;
      expect(find.text(s.providerDiscard), findsNothing);
      expect(find.text('Home'), findsOneWidget);

      // 3. Re-open, edit API key without saving -> Back MUST ask to discard.
      final route3 = nav.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => TranslationSettingsPage(repository: repo),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(keyField);
      await tester.enterText(keyField, 'sk-unsaved-edit');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(s.providerDiscard), findsOneWidget);
      await tester.tap(find.text(s.readerLeaveUnsaved));
      await tester.pumpAndSettle();
      await route3;
      expect(find.text('Home'), findsOneWidget);
    },
  );
}
