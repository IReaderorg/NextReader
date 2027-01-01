import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/platform/domain/operation_progress.dart';
import 'package:omnira/features/translation/data/translation_key_store.dart';
import 'package:omnira/features/translation/domain/reading_rules.dart';
import 'package:omnira/features/translation/domain/translation_keys.dart';
import 'package:omnira/features/translation/domain/translation_service.dart';
import 'package:omnira/features/translation/domain/translation_settings.dart';
import 'package:omnira/features/translation/presentation/editors.dart';
import 'package:omnira/features/translation/presentation/settings_page.dart';
import 'package:omnira/features/translation/presentation/translation_credentials.dart';
import 'package:omnira/features/translation/presentation/translation_notifications.dart';
import 'package:omnira/features/translation/presentation/translation_sheet.dart';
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

  testWidgets(
    'TranslationSheet resolves saved API key even when Translate is tapped immediately from TTS',
    (tester) async {
      final readGate = Completer<void>();
      final vault = _DelayedVault({
        'api_key.openAiCompatible': 'sk-tts-live',
      }, readGate);
      TranslationKeys.register(PlatformTranslationKeyStore(vault: vault));
      final repo = _FakeTranslationRepo()
        ..savedServer = const TranslationServer(
          'https://proxy.example.com/v1/chat/completions',
          provider: TranslationProviderKind.openAiCompatible,
          model: 'gpt-6-luna-free',
        );
      final service = _CapturingTranslationService();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: TranslationSheet(
              repository: repo,
              service: service,
              bookId: 1,
              chapterIndices: const [],
              title: 'Chapter 1',
              text: 'Hello from TTS',
            ),
          ),
        ),
      );
      // Let settings FutureBuilder finish while vault.read is still pending!
      await tester.pump();
      await tester.pump();
      final translateBtn = find.text('Translate');
      await tester.ensureVisible(translateBtn);
      await tester.tap(translateBtn);
      await tester.pump();

      // Now vault resolves; _submit must receive the saved key, never "".
      readGate.complete();
      await tester.pumpAndSettle();

      expect(service.submittedKeys, ['sk-tts-live']);
    },
  );

  testWidgets(
    'TranslationNotificationMonitor reports progress, controls, completion, and clears on privacy',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: const SizedBox.shrink(),
        ),
      );
      await tester.pumpAndSettle();
      final port = _MemoryNotificationPort();
      final tracker = OperationTracker(port, throttle: Duration.zero);
      final service = _CapturingTranslationService();
      var allowed = true;
      final strings = tester.element(find.byType(SizedBox)).l10n;

      service.snapshot = const TranslationSnapshot(
        tasks: [
          TranslationTask(
            id: 'bg-1',
            bookId: 1,
            chapterIndex: 0,
            title: 'Private Title',
            status: TranslationTaskStatus.running,
            done: 2,
            total: 5,
            foreground: false,
            saved: false,
            useGlossary: true,
            revision: 1,
          ),
        ],
      );

      final monitor = TranslationNotificationMonitor(
        service: service,
        strings: () => strings,
        allowed: () => allowed,
        notifications: tracker,
        pollInterval: const Duration(hours: 1),
      );
      monitor.attach();
      await tester.pump();

      expect(port.shown, isNotEmpty);
      final running = port.shown.last;
      expect(running.id, 'translation');
      expect(running.status, OperationStatus.running);
      expect(running.completed, 2);
      expect(running.total, 5);
      expect(running.title, isNot(contains('Private Title')));
      expect(running.controls?.pause, isNotNull);
      expect(running.controls?.cancel, isNotNull);

      // Triggering Pause from notification dispatches TranslationAction.pause.
      final pauseOk = await tracker.handleAction(
        'translation',
        running.controls!.id,
        'pause',
      );
      expect(pauseOk, isTrue);
      expect(service.actions, contains(TranslationAction.pause));

      // Completion posts a completion status.
      service.snapshot = const TranslationSnapshot(
        tasks: [
          TranslationTask(
            id: 'bg-1',
            bookId: 1,
            chapterIndex: 0,
            title: 'Private Title',
            status: TranslationTaskStatus.completed,
            done: 5,
            total: 5,
            foreground: false,
            saved: true,
            useGlossary: true,
            revision: 1,
          ),
        ],
      );
      monitor.sync();
      await tester.pump();
      expect(port.shown.last.status, OperationStatus.completed);

      // Privacy lock / incognito clears any active notification immediately.
      service.snapshot = const TranslationSnapshot(
        tasks: [
          TranslationTask(
            id: 'bg-2',
            bookId: 1,
            chapterIndex: 1,
            title: 'Secret',
            status: TranslationTaskStatus.running,
            done: 1,
            total: 3,
            foreground: false,
            saved: false,
            useGlossary: true,
            revision: 1,
          ),
        ],
      );
      monitor.sync();
      await tester.pump();
      allowed = false;
      monitor.sync();
      await tester.pump();
      expect(port.cleared, contains('translation'));

      monitor.dispose();
    },
  );

  testWidgets(
    'TranslationSheet surfaces HTTP status and provider detail on failed translation',
    (tester) async {
      TranslationKeys.register(
        PlatformTranslationKeyStore(
          vault: _FakeVault()
            ..values['api_key.openAiCompatible'] = 'sk-test-key',
        ),
      );
      final repo = _FakeTranslationRepo()
        ..savedServer = const TranslationServer(
          'https://router.example.com/v1/chat/completions',
          provider: TranslationProviderKind.openAiCompatible,
          model: 'gpt-6-luna-free',
        );
      final service = _CapturingTranslationService()
        ..submitSnapshot = const TranslationSnapshot(
          submitted: ['fg-err'],
          tasks: [
            TranslationTask(
              id: 'fg-err',
              bookId: 1,
              chapterIndex: null,
              title: 'Chapter 1',
              status: TranslationTaskStatus.failed,
              done: 0,
              total: 1,
              foreground: true,
              saved: false,
              useGlossary: true,
              revision: 0,
              issue: TranslationIssue.credentials,
              httpStatus: 403,
              detail: 'Model requires paid tier',
            ),
          ],
        );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: TranslationSheet(
              repository: repo,
              service: service,
              bookId: 1,
              chapterIndices: const [],
              title: 'Chapter 1',
              text: 'Hello',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(TranslationSheet)).l10n;
      await tester.tap(find.text(s.translate));
      await tester.pumpAndSettle();

      expect(find.text(s.savedTranslationCredentials), findsOneWidget);
      expect(find.text('HTTP 403 · Model requires paid tier'), findsOneWidget);
    },
  );
}

class _DelayedVault implements SecureVault {
  _DelayedVault(this.values, this.gate);
  final Map<String, String> values;
  final Completer<void> gate;

  @override
  Future<String?> read(String key) async {
    await gate.future;
    return values[key];
  }

  @override
  Future<void> replace(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _CapturingTranslationService extends Fake implements TranslationService {
  final submittedKeys = <String>[];
  final actions = <TranslationAction>[];
  TranslationSnapshot snapshot = const TranslationSnapshot();
  TranslationSnapshot? submitSnapshot;

  @override
  Future<TranslationSnapshot> submit({
    required int bookId,
    required List<int> chapterIndices,
    required int revision,
    required bool useGlossary,
    required String apiKey,
    String? text,
  }) async {
    submittedKeys.add(apiKey);
    return submitSnapshot ??
        const TranslationSnapshot(
          submitted: ['fg-1'],
          tasks: [
            TranslationTask(
              id: 'fg-1',
              bookId: 1,
              chapterIndex: null,
              title: 'Chapter 1',
              status: TranslationTaskStatus.completed,
              done: 1,
              total: 1,
              foreground: true,
              saved: false,
              useGlossary: true,
              revision: 0,
            ),
          ],
        );
  }

  @override
  Future<String> result(String id) async => 'Translated from TTS';

  @override
  Future<TranslationSnapshot> state() async => snapshot;

  @override
  Future<TranslationSnapshot> control(
    TranslationAction action, {
    String? id,
    String? apiKey,
  }) async {
    actions.add(action);
    if (action == TranslationAction.pause) {
      snapshot = TranslationSnapshot(paused: true, tasks: snapshot.tasks);
    }
    return snapshot;
  }
}

class _MemoryNotificationPort implements OperationNotificationPort {
  final shown = <OperationNotice>[];
  final cleared = <String>[];

  @override
  bool get supported => true;

  @override
  Future<void> ensurePermission() async {}

  @override
  Future<void> show(OperationNotice notice) async => shown.add(notice);

  @override
  Future<void> clear(String id) async => cleared.add(id);

  @override
  Future<void> clearAll() async => cleared.add('*');
}
