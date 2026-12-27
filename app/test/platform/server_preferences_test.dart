import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/main.dart' show startReader;
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/server_preferences_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../support/preference_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a failed settings read keeps the reader closed until retry', (
    tester,
  ) async {
    final store = FakeLegacyPreferences({'flutter.size': 26})
      ..available = false;
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    tester.binding.platformDispatcher.localesTestValue = const [Locale('es')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    final opened = <int?>[];
    await tester.pumpWidget(
      await startReader((preferences) {
        opened.add(preferences.getInt('size'));
        return const SizedBox.shrink();
      }),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(EmptyPanel));
    final labels = context.l10n;
    expect(Localizations.localeOf(context).languageCode, 'es');
    expect(find.text(labels.shelfUnavailable), findsOneWidget);
    expect(find.text(labels.shelfLoadFailed), findsOneWidget);
    expect(find.textContaining('OS preferences unavailable'), findsNothing);
    expect(opened, isEmpty);
    expect(store.reads, 1);

    await tester.tap(find.text(labels.retry));
    await tester.pumpAndSettle();
    expect(store.reads, 2);
    expect(opened, isEmpty);
    expect(find.text(labels.shelfLoadFailed), findsOneWidget);

    store.available = true;
    await tester.tap(find.text(labels.retry));
    await tester.pumpAndSettle();
    expect(store.reads, 3);
    expect(opened, [26]);
    expect(find.byType(EmptyPanel), findsNothing);
  });

  testWidgets(
    'Android recovers existing schedules once after a successful startup retry',
    (tester) async {
      final store = FakeLegacyPreferences({'flutter.size': 26})
        ..available = false;
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() => SharedPreferences.setMockInitialValues({}));

      const channel = MethodChannel('dev.nextreader.app/notifications');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      final pending = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        await pending.future;
        throw PlatformException(code: 'downloads.storage');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final opened = <int?>[];
      await tester.pumpWidget(
        await startReader((preferences) {
          opened.add(preferences.getInt('size'));
          return const SizedBox.shrink();
        }),
      );
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(opened, isEmpty);
      store.available = true;
      final labels = tester.element(find.byType(EmptyPanel)).l10n;
      await tester.tap(find.text(labels.retry));
      await tester.pump();
      await tester.pump();
      // The reader can open before WorkManager replies. Recovery never
      // dispatches the queue or requests a new grant.
      expect(opened, [26]);
      expect(calls.single.method, 'recoverSchedules');
      expect(calls.single.arguments, isNull);
      pending.complete();
      await tester.pumpAndSettle();
      expect(calls, hasLength(1));
      expect(find.byType(EmptyPanel), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    skip: kIsWeb,
  );

  testWidgets('a new profile opens immediately with no saved settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var opened = false;
    await tester.pumpWidget(
      await startReader((preferences) {
        expect(preferences.getKeys(), isEmpty);
        opened = true;
        return const SizedBox.shrink();
      }),
    );
    expect(opened, isTrue);
    expect(find.byType(EmptyPanel), findsNothing);
  });

  test(
    'a database outage cannot replay or mutate the retired OS store',
    () async {
      const old = <String, Object>{
        'flutter.theme': 'outdated',
        'flutter.$driveCredentialKey': 'synthetic obsolete token',
      };
      final legacy = FakeLegacyPreferences(Map.of(old));
      final secrets = FakeCredentialVault();
      var attempts = 0;
      final database = EngineDatabase.withResolver(() async {
        attempts++;
        throw StateError('temporary engine outage');
      });
      final store = SqlitePreferencesStore(
        legacy,
        database: database,
        credentials: CloudCredentialMigration(secrets),
      );

      await Future.wait([
        expectLater(store.getAll(), throwsStateError),
        expectLater(store.getAll(), throwsStateError),
      ]);
      expect(legacy.reads, 0);
      expect(secrets.entries, isEmpty);
      expect(attempts, 2);
      expect(await store.setValue('String', 'flutter.theme', 'new'), isFalse);
      expect(await store.remove('flutter.theme'), isFalse);
      expect(await store.clear(), isFalse);
      expect(attempts, greaterThan(2));
      expect(legacy.reads, 0);
      expect(await legacy.getAll(), old);
      expect(secrets.entries, isEmpty);
    },
  );
}
