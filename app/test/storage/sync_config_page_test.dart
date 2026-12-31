import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/library/presentation/backup_page.dart';
import 'package:omnira/features/storage/domain/sync_config.dart';
import 'package:omnira/features/storage/presentation/community_server.dart';
import 'package:omnira/features/storage/presentation/sync_backup_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

final class _ManualLibrary extends PreviewLibrary {
  int copies = 0;

  @override
  Future<bool> backup({bool Function()? stillApproved}) async {
    copies++;
    return true;
  }
}

final _url = find.byKey(const ValueKey('sync-project-url'));
final _key = find.byKey(const ValueKey('sync-project-key'));
final _approve = find.byKey(const ValueKey('cloud-confirm'));

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<AppStrings> _mount(
  WidgetTester tester,
  SyncConfigFixture store, {
  String language = 'en',
  double scale = 1,
  PreviewLibrary? library,
  SyncBackupTab? initialTab,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: SyncAndBackupPage(
        store: store,
        cloudStore: CloudFixture(),
        library: library,
        initialTab: initialTab,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(SyncAndBackupPage)).l10n;
}

void main() {
  testWidgets(
    'manual local backup opens the real action without rewriting old settings',
    (tester) async {
      const previous = SyncConfig(
        revision: 6,
        autoBackupEnabled: true,
        backupIntervalHours: 72,
        maxLocalBackups: 3,
        includeCovers: false,
      );
      final store = SyncConfigFixture(state: previous);
      final library = _ManualLibrary();
      final labels = await _mount(
        tester,
        store,
        library: library,
        initialTab: SyncBackupTab.backup,
      );

      expect(find.byType(BackupPage), findsOneWidget);
      expect(library.copies, 0);
      await _press(tester, find.text(labels.createBackup));
      expect(library.copies, 1);
      expect(find.text(labels.backupSaved), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text(labels.cloudCovers),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Scheduled local backups'), findsNothing);
      expect(find.text(labels.cloudCovers), findsOneWidget);
      expect(find.text('Every 3 days'), findsNothing);
      expect(find.textContaining('saved book covers'), findsOneWidget);
      expect(
        find.textContaining('create or delete local backups automatically'),
        findsOneWidget,
      );
      expect(store.state, same(previous));
      expect(store.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manual backup remains available when sync settings cannot load',
    (tester) async {
      final store = SyncConfigFixture()
        ..loadFailure = StateError('canary-private-root');
      final library = _ManualLibrary();
      final labels = await _mount(tester, store, library: library);
      expect(find.text(labels.cloudStorage), findsOneWidget);
      expect(find.text(labels.cloudCovers), findsNothing);
      expect(find.textContaining('canary-private-root'), findsNothing);
      await tester.tap(find.text(labels.backupAndRestore));
      await tester.pumpAndSettle();
      expect(find.byType(BackupPage), findsOneWidget);
      expect(library.copies, 0);
      await tester.tap(find.text(labels.cloudTitle));
      await tester.pumpAndSettle();
      store.loadFailure = null;
      await _press(tester, find.byKey(const ValueKey('cloud-retry')));
      expect(find.byKey(const ValueKey('sync-project-url')), findsOneWidget);
      expect(store.calls, isEmpty);
    },
  );

  testWidgets('manual backups explain covers in Spanish without a library', (
    tester,
  ) async {
    final store = SyncConfigFixture();
    final labels = await _mount(
      tester,
      store,
      language: 'es',
      initialTab: SyncBackupTab.backup,
    );
    expect(find.textContaining('portadas guardadas'), findsOneWidget);
    expect(find.textContaining(labels.backupAndRestore), findsWidgets);
    expect(find.text(labels.backupManageNow), findsNothing);
    expect(find.textContaining('saved book covers'), findsNothing);
    expect(store.calls, isEmpty);
    expect(find.text(labels.cloudCovers), findsOneWidget);
    expect(find.text('Include book covers'), findsNothing);
    store.next = const SyncConfig(revision: 1, includeCovers: false);
    await _press(tester, find.text(labels.cloudCovers));
    expect(store.covers, isFalse);
    expect(store.scheduled, isNull);
    expect(store.interval, isNull);
    expect(store.calls, [('update', 0)]);
    final toggle = find.widgetWithText(SwitchListTile, labels.cloudCovers);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    store.failure = StateError('canary-private-root');
    await _press(tester, find.text(labels.cloudCovers));
    expect(store.calls.last, ('update', 1));
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(find.text(labels.cloudStorage), findsOneWidget);
    expect(find.textContaining('canary-private-root'), findsNothing);
  });

  testWidgets('manual backup navigation fits narrow scaled Arabic', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(340, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final library = _ManualLibrary();
    await _mount(
      tester,
      SyncConfigFixture(),
      language: 'ar',
      scale: 1.35,
      library: library,
      initialTab: SyncBackupTab.backup,
    );
    expect(find.byType(BackupPage), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('أغلفة الكتب المحفوظة'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    final notice = find.textContaining('أغلفة الكتب المحفوظة');
    expect(Directionality.of(tester.element(notice)), TextDirection.rtl);
    expect(library.copies, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a saved key stays blank, unchanged unless replaced, and cannot be revealed',
    (tester) async {
      final store = SyncConfigFixture.connected();
      final labels = await _mount(tester, store);
      expect(
        tester.widget<TextField>(_url).controller!.text,
        store.state.singleUrl,
      );
      expect(tester.widget<TextField>(_key).controller!.text, isEmpty);
      await _press(tester, find.byTooltip(labels.cloudShowKey));
      expect(tester.widget<TextField>(_key).controller!.text, isEmpty);
      await _press(tester, find.text(labels.cloudSaveProject));
      expect(store.keys, [null]);
      await tester.enterText(_key, 'replacement');
      await _press(tester, find.text(labels.cloudSaveProject));
      expect(store.keys, [null, 'replacement']);
      expect(tester.widget<TextField>(_key).controller!.text, isEmpty);
      expect(tester.widget<TextField>(_key).obscureText, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the editable single URL stays separate from the sign-in override',
    (tester) async {
      final store = SyncConfigFixture(
        state: const SyncConfig(
          revision: 12,
          configured: true,
          hasSingleKey: true,
          hasOverrides: true,
          singleUrl: 'https://single.example',
          authUrl: 'https://auth.example',
        ),
      );
      final labels = await _mount(tester, store);
      expect(
        tester.widget<TextField>(_url).controller!.text,
        'https://single.example',
      );
      expect(find.textContaining('https://auth.example'), findsOneWidget);
      await _press(tester, find.text(labels.cloudSaveProject));
      expect(find.text(labels.syncConfigReplace), findsOneWidget);
      await _press(tester, find.text(labels.cancel).last);
      expect(store.calls, isEmpty);
      await _press(tester, find.text(labels.cloudSaveProject));
      await _press(tester, _approve);
      expect(store.calls, [('project', 12)]);
      expect(store.urls, ['https://single.example']);
      expect(store.keys, [null]);
    },
  );

  testWidgets(
    'a stale revision on the same project keeps the unsaved editor draft',
    (tester) async {
      const endpoint = 'https://initial.example';
      final store = SyncConfigFixture.connected(url: endpoint);
      final labels = await _mount(tester, store);
      const draft = 'https://pending.example';
      await tester.enterText(_url, draft);
      store.state = const SyncConfig(
        revision: 2,
        singleUrl: endpoint,
        authUrl: endpoint,
        readingUrl: endpoint,
        libraryUrl: endpoint,
        hasSingleKey: true,
        configured: true,
        includeCovers: false,
      );
      store.failure = const SyncConfigFailure(SyncConfigIssue.stale, 'project');
      await _press(tester, find.text(labels.cloudSaveProject));
      await _press(tester, _approve);
      expect(store.calls, [('project', 1)]);
      expect(tester.widget<TextField>(_url).controller!.text, draft);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a stale Spanish edit neither retries nor overwrites unsaved input without approval',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = SyncConfigFixture.connected();
      final labels = await _mount(tester, store, language: 'es', scale: 1.35);
      await tester.enterText(_url, 'https://pending.example');
      store.state = const SyncConfig(
        revision: 2,
        singleUrl: 'https://other.example',
      );
      store.failure = const SyncConfigFailure(
        SyncConfigIssue.stale,
        'private-info',
      );
      await _press(tester, find.text(labels.cloudSaveProject));
      expect(find.textContaining('La configuración cambió'), findsOneWidget);
      expect(find.textContaining('private-info'), findsNothing);
      await _press(tester, find.text(labels.cancel).last);
      expect(
        tester.widget<TextField>(_url).controller!.text,
        'https://pending.example',
      );
      await _press(tester, find.text(labels.cloudSaveProject));
      await _press(tester, _approve);
      expect(store.calls, [('project', 1), ('project', 1)]);
      expect(
        tester.widget<TextField>(_url).controller!.text,
        'https://other.example',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'import forwards the snippet once, and only explicit export writes a key to the clipboard',
    (tester) async {
      final store = SyncConfigFixture.connected()
        ..exportText = '{"key":"public-export"}';
      final labels = await _mount(tester, store);
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await _press(tester, find.text(labels.cloudImportConfig));
      expect(find.text(labels.syncConfigImportReplace), findsOneWidget);
      const snippet =
          'supabase.url=https://reader.example\nsupabase.key=public';
      await tester.enterText(
        find.byKey(const ValueKey('supabase-import-input')),
        snippet,
      );
      await _press(tester, find.text(labels.importAction).last);
      expect(store.imported, snippet);
      expect(store.calls, [('import', 1)]);
      await _press(tester, find.text(labels.cloudExportConfig));
      expect(find.text(labels.syncConfigCopy), findsOneWidget);
      expect(copied, isNull);
      await _press(tester, find.text(labels.cancel).last);
      expect(store.calls, [('import', 1)]);
      await _press(tester, find.text(labels.cloudExportConfig));
      await _press(tester, _approve);
      expect(store.calls.last, ('export', 1));
      expect(copied, store.exportText);
      expect(find.textContaining('public-export'), findsNothing);
    },
  );

  testWidgets(
    'review state blocks export and permits explicit clearing in Arabic',
    (tester) async {
      final store = SyncConfigFixture(
        state: const SyncConfig(revision: 4, requiresReview: true),
      );
      final labels = await _mount(tester, store, language: 'ar', scale: 1.2);
      // The project editor and the blocked sync queue each explain the issue.
      final warning = find.textContaining('بعض إعدادات المشاريع');
      expect(
        find.descendant(
          of: find.byType(CommunityServerEditor),
          matching: warning,
        ),
        findsOneWidget,
      );
      expect(warning, findsNWidgets(2));
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('cloud-sync-queue')),
            )
            .onPressed,
        isNull,
      );
      expect(find.text(labels.cloudExportConfig), findsNothing);
      expect(tester.widget<TextField>(_url).textDirection, TextDirection.ltr);
      await _press(tester, find.text(labels.clear).first);
      expect(store.calls, isEmpty);
      store.next = const SyncConfig(revision: 5);
      await _press(tester, _approve);
      expect(store.calls, [('clear', 4)]);
      expect(find.text(labels.syncConfigReview), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
