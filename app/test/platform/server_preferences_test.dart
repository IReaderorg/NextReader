import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/server_preferences_io.dart';

import '../support/preference_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

      final reads = await Future.wait([store.getAll(), store.getAll()]);
      expect(legacy.reads, 0);
      expect(secrets.entries, isEmpty);
      expect(reads, everyElement(isEmpty));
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
