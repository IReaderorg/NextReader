import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/engine_io.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';
import 'package:nextreader/platform/server_preferences_io.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

class _Legacy extends InMemorySharedPreferencesStore {
  _Legacy(super.data) : super.withData();

  int reads = 0;
  bool available = true;
  bool allowRemove = true;

  @override
  Future<bool> remove(String key) async =>
      allowRemove && await super.remove(key);

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    reads++;
    if (!available) throw StateError('OS preferences unavailable');
    return super.getAllWithParameters(parameters);
  }
}

class _Secrets implements ConditionalVault {
  final entries = <String, String>{};
  bool locked = false;

  @override
  Future<String?> read(String key) async {
    if (locked) throw StateError('Device locked');
    return entries[key];
  }

  @override
  Future<void> replace(String key, String? value) async {
    if (value == null) {
      entries.remove(key);
    } else {
      entries[key] = value;
    }
  }

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) async {
    if (entries[key] != expected) return false;
    await replace(key, value);
    return true;
  }
}

void preferenceTests() {
  group('Native preferences', () {
    late String db;
    late _Secrets secrets;

    setUp(() async {
      await ensureEngine();
      final dir = await Directory.systemTemp.createTemp('nextreader-prefs-');
      addTearDown(() => dir.delete(recursive: true));
      db = '${dir.path}/library.sqlite3';
      addTearDown(() => api.releaseIdleLibrary(db: db));
      secrets = _Secrets();
    });

    SqlitePreferencesStore open(_Legacy legacy) => SqlitePreferencesStore(
      legacy,
      database: db,
      credentials: CloudVault(secrets),
    );

    testWidgets('merges missing OS settings once and respects clear', (
      tester,
    ) async {
      await api.kvSet(
        db: db,
        key: 'flutter.size',
        valueType: 'Int',
        valueJson: '23',
      );
      final legacy = _Legacy({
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
      final legacy = _Legacy({'flutter.book': 7})..available = false;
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
      final legacy = _Legacy({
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
      final legacy = _Legacy({secret: 'synthetic', 'flutter.dark': true})
        ..allowRemove = false;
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
      final legacy = _Legacy({secret: 'obsolete', 'flutter.dark': true});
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
      final legacy = _Legacy({secret: 'synthetic', 'flutter.size': 17});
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
