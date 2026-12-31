import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/storage/domain/sync_config.dart';
import 'package:omnira/features/storage/presentation/sync_backup_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../security/session_case.dart' show TestVault, TestVerifier;
import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

Future<void> _press(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);
  const channel = MethodChannel('dev.omnira.app/folders');
  const schedule = ValueKey('backup-schedule');
  const accept = ValueKey('backup-schedule-approve');
  const refresh = ValueKey('backup-schedule-refresh');
  final calls = <MethodCall>[];
  var policy = <String, Object>{'state': 'off'};
  var failNextStatus = false;

  Future<AppStrings> mount(
    WidgetTester tester, {
    bool protected = false,
    bool stopSupported = true,
    bool retentionSupported = false,
    String language = 'es',
    double scale = 1,
  }) async {
    // Scheduling requires a foreground route before it can request consent.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    policy = {
      'state': 'off',
      if (retentionSupported) 'retentionSupported': true,
    };
    failNextStatus = false;
    calls.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'backupSchedule') {
        if (failNextStatus) {
          failNextStatus = false;
          throw PlatformException(code: 'status', message: 'private details');
        }
        return policy;
      }
      calls.add(call);
      if (call.method == 'approveBackups') {
        policy = {
          'state': 'active',
          'hours': 72,
          'maximum': 3,
          'covers': false,
          'saved': 0,
        };
      } else if (call.method == 'stopBackups') {
        if (!stopSupported) throw MissingPluginException();
        policy = {'state': 'off'};
      }
      return true;
    });
    final security = SecurityController(
      AppLock(TestVault(), TestVerifier()),
      protect: (_) async => true,
      supportsDevice: () async => false,
      authenticate: (_) async => false,
    );
    await security.load();
    if (protected) await security.session.setSecret(SecretKind.pin, '4567');
    addTearDown(() {
      security.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: SecurityScope(controller: security, child: child!),
        ),
        home: SyncAndBackupPage(
          library: PreviewLibrary(),
          initialTab: SyncBackupTab.backup,
          store: SyncConfigFixture(
            state: const SyncConfig(
              autoBackupEnabled: true,
              backupIntervalHours: 72,
              maxLocalBackups: 3,
              includeCovers: false,
            ),
          ),
          cloudStore: CloudFixture(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(SyncAndBackupPage)).l10n;
  }

  testWidgets(
    'a legacy flag never starts a schedule and consent is destination-specific',
    (tester) async {
      final s = await mount(tester);
      final tile = find.byKey(schedule);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
      expect(calls, isEmpty);
      await _press(tester, tile);
      final dialog = find.byType(AlertDialog);
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNull);
      expect(calls, isEmpty);
      expect(find.text(s.cloudScheduleConsent), findsOneWidget);
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining('Download/Omnira Backups'),
        ),
        findsOneWidget,
      );
      await _press(
        tester,
        find.descendant(of: dialog, matching: find.text(s.cancel)),
      );
      expect(dialog, findsNothing);
      expect(calls, isEmpty);
      expect(tester.widget<SwitchListTile>(tile).onChanged, isNotNull);
      await _press(tester, tile);
      await _press(tester, find.byKey(accept));
      expect(calls.single.method, 'approveBackups');
      expect(calls.single.arguments, {
        'consent': true,
        'destination': 'primaryDownloadsV1',
        'hours': 72,
        'maximum': 3,
        'covers': false,
      });
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      policy = {...policy, 'state': 'full', 'saved': 3};
      await _press(tester, find.byKey(refresh));
      expect(find.text(s.cloudScheduleFull), findsOneWidget);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(calls, hasLength(1));
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a failed status read keeps reviewed options but requires new consent',
    (tester) async {
      final s = await mount(tester, retentionSupported: true);
      final dialog = find.byType(AlertDialog);
      Finder option(String label) =>
          find.descendant(of: dialog, matching: find.text(label));
      await _press(tester, find.byKey(schedule));
      await _press(tester, option(s.formatNumber(48)));
      await _press(tester, option(s.backupRetention));
      await _press(tester, option(s.formatNumber(7)));
      await _press(tester, option(s.cloudCovers));
      await _press(tester, option(s.backupRollingConsent));
      failNextStatus = true;
      await _press(tester, find.byKey(accept));
      expect(calls, isEmpty);
      expect(find.text(s.cloudScheduleError), findsOneWidget);
      expect(find.textContaining('private details'), findsNothing);
      expect(
        tester.widget<SwitchListTile>(find.byKey(schedule)).value,
        isFalse,
      );

      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await _press(tester, find.text(s.retry));
      for (final selected in [48, 7]) {
        final chip = find.ancestor(
          of: option(s.formatNumber(selected)),
          matching: find.byType(ChoiceChip),
        );
        expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
      }
      final consent = find.widgetWithText(
        CheckboxListTile,
        s.backupRollingConsent,
      );
      expect(tester.widget<CheckboxListTile>(consent).value, isFalse);
      expect(tester.widget<FilledButton>(find.byKey(accept)).onPressed, isNull);
      expect(calls, isEmpty);
      await _press(tester, consent);
      await _press(tester, find.byKey(accept));
      expect(calls.single.method, 'approveBackups');
      expect(calls.single.arguments, {
        'consent': true,
        'destination': 'primaryDownloadsV1',
        'hours': 48,
        'maximum': 3,
        'covers': true,
        'rolling': true,
        'trashConsent': true,
        'days': 7,
        'mib': 0,
      });
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'an unlocked session with a PIN still forbids unattended exports',
    (tester) async {
      final s = await mount(tester, protected: true);
      expect(find.text(s.cloudScheduleLocked), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byKey(schedule)).onChanged,
        isNull,
      );
      expect(calls, isEmpty);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'turning off a running schedule withdraws only the backup grant',
    (tester) async {
      await mount(tester);
      final tile = find.byKey(schedule);
      await _press(tester, tile);
      await _press(tester, find.byKey(accept));
      await _press(tester, tile);
      expect(calls.map((call) => call.method), [
        'approveBackups',
        'stopBackups',
      ]);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'Stop cannot fall back to revoking library updates on an older adapter',
    (tester) async {
      final s = await mount(tester, stopSupported: false);
      final tile = find.byKey(schedule);
      await _press(tester, tile);
      await _press(tester, find.byKey(accept));
      policy = {'state': 'interrupted'};
      await _press(tester, find.byKey(refresh));
      await _press(tester, find.text(s.cloudScheduleStop));
      expect(calls.map((call) => call.method), [
        'approveBackups',
        'stopBackups',
      ]);
      expect(find.text(s.cloudScheduleError), findsOneWidget);
      expect(find.text(s.cloudScheduleInterrupted), findsOneWidget);
      expect(find.text(s.cloudScheduleStop), findsOneWidget);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a narrow Arabic confirmation cannot outlive a resume check',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final s = await mount(tester, language: 'ar', scale: 1.25);
      await tester.scrollUntilVisible(
        find.byKey(schedule),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await _press(tester, find.byKey(schedule));
      final notice = find.text(s.cloudScheduleConsent);
      expect(Directionality.of(tester.element(notice)), TextDirection.rtl);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await _press(tester, find.byKey(accept));
      expect(calls, isEmpty);
      expect(find.text(s.libraryCareScheduleReview), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byKey(schedule)).value,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );
}
