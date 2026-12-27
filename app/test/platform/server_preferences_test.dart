import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/main.dart' show startReader;
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';
import 'package:nextreader/platform/server_preferences_io.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../security/session_case.dart' show TestVault, TestVerifier;
import '../support/preference_fixtures.dart';

class _ServerOwnedProfile extends FakeLegacyPreferences {
  _ServerOwnedProfile() : super({'flutter.size': 26});
  bool inUse = true;
  DesktopUnlock? unlock;

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    if (inUse) throw DesktopProfileUnavailable(unlock: unlock);
    return super.getAllWithParameters(parameters);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('a server-owned library stays closed until a successful retry', (
    tester,
  ) async {
    final store = _ServerOwnedProfile();
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final opened = <int?>[];
    await tester.pumpWidget(
      await startReader((preferences) {
        opened.add(preferences.getInt('size'));
        return const SizedBox.shrink();
      }),
    );
    await tester.pumpAndSettle();
    final labels = tester.element(find.byType(EmptyPanel)).l10n;
    expect(find.text(labels.shelfDesktopBlocked), findsOneWidget);
    expect(opened, isEmpty);
    expect(store.reads, 0);
    store.inUse = false;
    await tester.tap(find.text(labels.retry));
    await tester.pumpAndSettle();
    expect(opened, [26]);
    expect(find.byType(EmptyPanel), findsNothing);
  });

  testWidgets(
    'Windows startup retry reads a PIN set while the profile was unavailable',
    (tester) async {
      final store = _ServerOwnedProfile();
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final vault = TestVault();
      final lock = AppLock(vault, TestVerifier());
      Future<void>? opened;
      await tester.pumpWidget(
        await startReader(
          (_) => const SizedBox.shrink(),
          prepareSecurity: () {
            opened = lock.open();
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, isNull);
      vault.saved = const PrivacyProfile(
        credential: (kind: SecretKind.pin, verifier: 'synthetic'),
      );
      store.inUse = false;
      final labels = tester.element(find.byType(EmptyPanel)).l10n;
      await tester.tap(find.text(labels.retry));
      await tester.pumpAndSettle();
      expect(opened, isNotNull);
      await opened;
      expect(lock.ready, isTrue);
      expect(lock.locked, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    skip: kIsWeb,
  );

  testWidgets(
    'both Windows locks require fresh approval before loading preferences',
    (tester) async {
      final store = _ServerOwnedProfile();
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.platformDispatcher.localesTestValue = const [Locale('es')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      final submitted = <String>[];
      final held = Completer<DesktopAdmission?>();
      final lock = AppLock(
        TestVault()
          ..saved = const PrivacyProfile(
            credential: (kind: SecretKind.pin, verifier: 'native'),
          ),
        TestVerifier(),
      );
      Future<void>? opened;
      store.unlock = (secret) async {
        submitted.add(secret);
        if (secret == '1234') return held.future;
        if (secret != ' exact password ') return null;
        return () {
          store.inUse = false;
        };
      };
      await tester.pumpWidget(
        await startReader(
          (_) => const SizedBox.shrink(),
          prepareSecurity: () {
            opened = lock.open();
          },
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final labels = tester.element(field).l10n;
      expect(find.text(labels.desktopBrowserLock), findsOneWidget);
      expect(tester.widget<TextField>(field).obscureText, isTrue);
      Future<void> submit(String secret) async {
        await tester.enterText(field, secret);
        await tester.tap(find.text(labels.unlockApp));
        await tester.pumpAndSettle();
      }

      await tester.enterText(field, 'private');
      await tester.tap(find.byTooltip(labels.safeShowPassword));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).obscureText, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).obscureText, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await submit('0000');
      expect(find.text(labels.safeLockWrong), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(store.reads, 0);
      await submit('1234');
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      held.complete(() {
        store.inUse = false;
      });
      await tester.pumpAndSettle();
      expect(store.inUse, isTrue);
      expect(opened, isNull);
      expect(store.reads, 0);
      await submit(' exact password ');
      expect(submitted, ['0000', '1234', ' exact password ']);
      expect(store.inUse, isFalse);
      expect(opened, isNotNull);
      await opened;
      expect(lock.ready, isTrue);
      expect(lock.locked, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    skip: kIsWeb,
  );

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
