import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/source_report_sheet.dart';
import 'package:nextreader/features/storage/data/sync_config_store.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';
import 'package:nextreader/features/storage/presentation/sync_backup_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_fixture.dart';

void main() {
  test(
    'SyncConfig validates Supabase URLs and persists via SharedPreferences',
    () async {
      expect(SyncConfig.validateSupabaseUrl(''), isNull);
      expect(
        SyncConfig.validateSupabaseUrl('https://demo.supabase.co'),
        isNull,
      );
      expect(SyncConfig.validateSupabaseUrl('http://127.0.0.1:54321'), isNull);
      expect(
        SyncConfig.validateSupabaseUrl('http://public.example.org'),
        isNotNull,
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesSyncConfigStore(prefs);
      const config = SyncConfig(
        supabaseUrl: 'https://demo.supabase.co',
        supabaseAnonKey: 'anon-key-xyz',
        autoBackupEnabled: true,
        backupIntervalHours: 168,
        wifiSyncEnabled: true,
        wifiSyncPort: 19000,
      );
      await store.save(config);

      final reopened = await SharedPreferencesSyncConfigStore(prefs).load();
      expect(reopened.hasSupabase, isTrue);
      expect(reopened.supabaseUrl, 'https://demo.supabase.co');
      expect(reopened.backupIntervalHours, 168);
      expect(reopened.wifiSyncEnabled, isTrue);
      expect(reopened.wifiSyncPort, 19000);
    },
  );

  testWidgets(
    'SyncAndBackupPage saves WiFi Sync, Supabase, and backup preferences',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesSyncConfigStore(prefs);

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
      await tester.tap(find.text('Enable LAN WiFi access'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(command);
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
      await tester.tap(find.text('Save Supabase'));
      await tester.pumpAndSettle();

      final saved = await store.load();
      expect(saved.wifiSyncEnabled, isTrue);
      expect(saved.hasSupabase, isTrue);
      expect(saved.supabaseUrl, 'https://reader.supabase.co');
    },
  );

  testWidgets('WiFi controls follow the selected interface language', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: SyncAndBackupPage(
          store: SharedPreferencesSyncConfigStore(prefs),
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
