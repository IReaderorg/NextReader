import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/bridge/wire.dart' as wire;
import 'package:nextreader/features/storage/data/sync_config_store.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';
import 'package:nextreader/features/storage/presentation/sync_backup_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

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
      home: SyncAndBackupPage(store: store, cloudStore: CloudFixture()),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(SyncAndBackupPage)).l10n;
}

void main() {
  test('both bridge spellings resolve the typed project roles', () {
    expect(
      wire.SyncProject.values.map(syncProjectName),
      unorderedEquals([
        'single',
        ...SyncProject.values.map((role) => role.name),
      ]),
    );
  });

  testWidgets(
    'a saved key stays blank, unchanged unless replaced, and cannot be revealed',
    (tester) async {
      final store = SyncConfigFixture.connected(key: 'saved-public-key');
      final labels = await _mount(tester, store);
      expect(
        tester.widget<TextField>(_url).controller!.text,
        store.state.singleUrl,
      );
      expect(tester.widget<TextField>(_key).controller!.text, isEmpty);
      await _press(tester, find.byTooltip(labels.cloudShowKey));
      expect(find.textContaining('saved-public-key'), findsNothing);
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
      expect(find.textContaining('بعض إعدادات المشاريع'), findsOneWidget);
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
