import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/server_preferences_io.dart';

import '../test/support/preference_fixtures.dart';

void preferenceTests() {
  group('Native preferences', () {
    late String db;
    late FakeCredentialVault secrets;

    setUp(() async {
      await ensureEngine();
      final dir = await Directory.systemTemp.createTemp('nextreader-prefs-');
      addTearDown(() => dir.delete(recursive: true));
      db = '${dir.path}/library.sqlite3';
      addTearDown(() => api.releaseIdleLibrary(db: db));
      secrets = FakeCredentialVault();
    });

    SqlitePreferencesStore open(FakeLegacyPreferences legacy) =>
        SqlitePreferencesStore(
          legacy,
          database: EngineDatabase(db),
          credentials: CloudCredentialMigration(secrets),
        );

    testWidgets('a temporary engine outage retries before trusting OS data', (
      tester,
    ) async {
      const secret = 'flutter.$driveCredentialKey';
      final legacy = FakeLegacyPreferences({
        secret: 'obsolete',
        'flutter.size': 10,
        'flutter.dark': true,
      });
      await api.kvSet(
        db: db,
        key: 'flutter.size',
        valueType: 'Int',
        valueJson: '24',
      );
      var attempts = 0;
      final database = EngineDatabase.withResolver(() async {
        if (++attempts == 1) throw StateError('temporary path outage');
        return db;
      });
      final store = SqlitePreferencesStore(
        legacy,
        database: database,
        credentials: CloudCredentialMigration(secrets),
      );
      expect(await store.getAll(), {'flutter.size': 24, 'flutter.dark': true});
      expect(attempts, 2);
      expect(legacy.reads, 1);
      expect(secrets.entries, isEmpty);
      expect(await api.kvNativeImported(db: db), isTrue);
      expect(await store.setValue('Int', 'flutter.size', 26), isTrue);
      expect((await open(legacy).getAll())['flutter.size'], 26);
      expect(legacy.reads, 1);
      expect((await legacy.getAll())['flutter.size'], 10);
      expect(await legacy.getAll(), isNot(contains(secret)));
    });

    testWidgets('merges missing OS settings once and respects clear', (
      tester,
    ) async {
      await api.kvSet(
        db: db,
        key: 'flutter.size',
        valueType: 'Int',
        valueJson: '23',
      );
      final legacy = FakeLegacyPreferences({
        'flutter.size': 12,
        'flutter.dark': true,
        'flutter.spacing': 1.25,
        'flutter.tags': ['日', 'sky'],
      });
      final store = open(legacy);
      final results = await Future.wait([store.getAll(), store.getAll()]);
      expect(results.first, {
        'flutter.size': 23,
        'flutter.dark': true,
        'flutter.spacing': 1.25,
        'flutter.tags': ['日', 'sky'],
      });
      expect(results.last, results.first);
      expect(legacy.reads, 1);
      expect(await store.clear(), isTrue);
      await api.releaseIdleLibrary(db: db);
      expect(await open(legacy).getAll(), isEmpty);
      expect(legacy.reads, 1);
    });

    testWidgets('a failed OS read can retry on the next access', (
      tester,
    ) async {
      final legacy = FakeLegacyPreferences({'flutter.book': 7})
        ..available = false;
      final store = open(legacy);
      expect(await store.getAll(), isEmpty);
      await store.setValue('String', 'flutter.theme', 'light');
      expect(await store.getAll(), {'flutter.theme': 'light'});
      legacy.available = true;
      expect(await store.getAll(), {
        'flutter.theme': 'light',
        'flutter.book': 7,
      });
    });

    testWidgets('a bad value rolls back the batch and remains repairable', (
      tester,
    ) async {
      const bad = 'flutter.bad';
      final legacy = FakeLegacyPreferences({
        'flutter.first': true,
        bad: ''.padRight(512 * 1024 + 1, 'a'),
      });
      final store = open(legacy);
      expect(await store.getAll(), isEmpty);
      expect(await api.kvGetAll(db: db), isEmpty);
      expect(await store.remove('flutter.first'), isFalse);
      expect(await store.clear(), isFalse);
      expect(await api.kvNativeImported(db: db), isFalse);
      expect((await legacy.getAll())['flutter.first'], isTrue);
      await legacy.setValue('String', bad, 'fixed');
      expect(await store.getAll(), {'flutter.first': true, bad: 'fixed'});
    });

    testWidgets('a failed credential removal retries without replacing it', (
      tester,
    ) async {
      const secret = 'flutter.$supabaseCredentialKey';
      final legacy = FakeLegacyPreferences({
        secret: 'synthetic',
        'flutter.dark': true,
      })..allowRemove = false;
      final store = open(legacy);
      expect(await store.getAll(), isEmpty);
      expect(secrets.entries[supabaseCredentialKey], 'synthetic');
      expect(await api.kvNativeImported(db: db), isFalse);
      secrets.entries[supabaseCredentialKey] = 'refreshed';
      legacy.allowRemove = true;
      expect(await store.getAll(), {'flutter.dark': true});
      expect(await legacy.getAll(), isNot(contains(secret)));
      expect(secrets.entries[supabaseCredentialKey], 'refreshed');
      expect(await api.kvNativeImported(db: db), isTrue);
    });

    testWidgets('an obsolete OS token is not restored after sign-out', (
      tester,
    ) async {
      await api.kvSet(
        db: db,
        key: 'flutter.size',
        valueType: 'Int',
        valueJson: '28',
      );
      const secret = 'flutter.$driveCredentialKey';
      final legacy = FakeLegacyPreferences({
        secret: 'obsolete',
        'flutter.dark': true,
      });
      expect(await open(legacy).getAll(), {
        'flutter.size': 28,
        'flutter.dark': true,
      });
      expect(secrets.entries, isEmpty);
      expect(await legacy.getAll(), isNot(contains(secret)));
    });

    testWidgets('an interrupted vault transfer resumes without plaintext', (
      tester,
    ) async {
      const secret = 'flutter.$driveCredentialKey';
      final legacy = FakeLegacyPreferences({
        secret: 'synthetic',
        'flutter.size': 17,
      });
      secrets.locked = true;
      final store = open(legacy);
      final first = await store.getAll();
      expect(first, isNot(contains(secret)));
      expect((await legacy.getAll())[secret], 'synthetic');
      await store.setValue('String', 'flutter.theme', 'dark');
      expect(
        (await api.kvGetAll(db: db)).any((e) => isCloudCredential(e.key)),
        isFalse,
      );
      await api.releaseIdleLibrary(db: db);
      secrets.locked = false;
      expect(await open(legacy).getAll(), {
        'flutter.size': 17,
        'flutter.theme': 'dark',
      });
      expect(secrets.entries[driveCredentialKey], 'synthetic');
      expect(await legacy.getAll(), isNot(contains(secret)));
      expect(
        (await api.kvGetAll(db: db)).any((e) => isCloudCredential(e.key)),
        isFalse,
      );
    });
  });
}
