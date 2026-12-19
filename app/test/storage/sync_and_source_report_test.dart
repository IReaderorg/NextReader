import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/source_report_sheet.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';
import 'package:nextreader/features/storage/presentation/sync_backup_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

void main() {
  testWidgets(
    'SyncAndBackupPage saves WiFi Sync, Supabase, and backup preferences',
    (tester) async {
      final store = SyncConfigFixture();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: SyncAndBackupPage(store: store, cloudStore: CloudFixture()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sync & Cloud Backup'), findsOneWidget);
      final command = find.widgetWithText(
        TextButton,
        'Copy LAN command (0.0.0.0:18787)',
      );
      expect(tester.widget<TextButton>(command).enabled, isFalse);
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
      store.next = const SyncConfig(revision: 1, wifiSyncEnabled: true);
      await tester.tap(find.text('Enable LAN WiFi access'));
      await tester.pumpAndSettle();
      expect(store.wifi, isTrue);
      await tester.ensureVisible(command);
      await tester.pumpAndSettle();
      await tester.tap(command);
      await tester.pumpAndSettle();
      expect(copied, './tool/dev.ps1 serve -Lan -Bind 0.0.0.0:18787');

      await tester.enterText(
        find.widgetWithText(TextField, 'Supabase project URL'),
        'https://reader.supabase.co',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Supabase anon key'),
        'public-anon-token',
      );
      await tester.ensureVisible(find.text('Save Supabase'));
      await tester.pumpAndSettle();
      store.next = const SyncConfig(
        revision: 2,
        singleUrl: 'https://reader.supabase.co',
        hasSingleKey: true,
        configured: true,
        wifiSyncEnabled: true,
      );
      await tester.tap(find.text('Save Supabase'));
      await tester.pumpAndSettle();

      expect(store.calls, [('update', 0), ('project', 1)]);
      expect(store.urls, ['https://reader.supabase.co']);
      expect(store.keys, ['public-anon-token']);
      final savedKey = tester.widget<TextField>(
        find.byKey(const ValueKey('sync-project-key')),
      );
      expect(savedKey.controller!.text, isEmpty);
      expect(find.text('Your Supabase project is configured.'), findsOneWidget);
      await tester.ensureVisible(find.text('Scheduled local backups'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scheduled local backups'));
      await tester.pumpAndSettle();
      expect(store.scheduled, isTrue);
      expect(store.calls.last, ('update', 2));
    },
  );

  testWidgets('WiFi controls follow the selected interface language', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: SyncAndBackupPage(
          store: SyncConfigFixture(),
          cloudStore: CloudFixture(),
          focusWifi: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sincronización WiFi'), findsOneWidget);
    expect(find.text('Activar el acceso por WiFi local'), findsOneWidget);
    expect(find.text('Save Supabase'), findsNothing);
  });

  testWidgets('Source report formats diagnostics and opens cleanly', (
    tester,
  ) async {
    final item = InstalledSource(
      Source(
        id: 'org.example.novel',
        name: 'Novel Archive',
        base: Uri.parse('https://novel.example.org'),
        language: 'en',
        version: 2,
        sha256: 'a' * 64,
        origins: const ['https://novel.example.org'],
        coverOrigins: const ['https://cdn.example.org'],
      ),
      Uri.parse('https://repo.example.org/index.json'),
      true,
    );

    final report = buildSourceReport(item);
    expect(report, contains('Novel Archive'));
    expect(report, contains('https://cdn.example.org'));
    expect(report, contains('SHA-256: ${'a' * 64}'));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showSourceReportSheet(context, item),
              child: const Text('Open report'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open report'));
    await tester.pumpAndSettle();

    expect(find.text('Source report'), findsOneWidget);
    expect(find.text('Recover / reinstall'), findsOneWidget);
  });
}
