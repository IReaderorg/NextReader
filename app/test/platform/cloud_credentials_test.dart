import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/platform/cloud_credentials.dart';

import '../support/preference_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const driveKey = 'storage.googleDriveTokens.v1';

  late FakeCredentialVault destination;
  setUp(() => destination = FakeCredentialVault());

  test('a pre-SQLite OS copy cannot revive a signed-out account', () async {
    final legacy = <String, Object>{'flutter.$driveKey': 'stale'};
    await importCloudCredentials(
      vault: destination,
      values: legacy,
      superseded: true,
      remove: (key) async {
        legacy.remove(key);
      },
    );
    expect(await destination.read(driveKey), isNull);
    expect(legacy, isEmpty);
  });

  test('a late device key write cannot overwrite a removed value', () async {
    await destination.replace(driveKey, 'original');
    await destination.replace(driveKey, null);
    expect(
      await destination.replaceIfUnchanged(driveKey, 'original', 'late'),
      isFalse,
    );
    expect(await destination.read(driveKey), isNull);
  });

  test('unavailable vault never blocks the reader or resurrects a signed-out session', () async {
    final wrapped = CloudCredentialMigration(destination);
    var locked = true;
    await wrapped.upgrade((vault) async {
      if (locked) throw StateError('locked');
      await vault.importLegacy(driveKey, 'old');
    });
    await expectLater(wrapped.retryPending(), throwsStateError);
    locked = false;
    await wrapped.retryPending();
    expect(destination.entries[driveKey], 'old');
    await destination.replace(driveKey, null);
    await wrapped.retryPending();
    expect(await destination.read(driveKey), isNull);
  });

  test('legacy migration waits for engine acknowledgement, retries and preserves newer secrets', () async {
    final legacy = <String, Object>{
      'flutter.$driveKey': 'stale',
      'flutter.$supabaseCredentialKey': 'old session',
      'flutter.setting': true,
    };
    Future<void> run(FakeCredentialVault vault) => importCloudCredentials(
      vault: vault,
      values: legacy,
      remove: (key) async {
        legacy.remove(key);
      },
    );
    await expectLater(
      run(FakeCredentialVault()..locked = true),
      throwsStateError,
    );
    expect(legacy.length, 3);
    await destination.replace(driveKey, 'newer session');
    await run(destination);
    await run(destination);
    expect(await destination.read(driveKey), 'newer session');
    expect(await destination.read(supabaseCredentialKey), 'old session');
    expect(legacy, {'flutter.setting': true});
  });

  test('a partial OS transfer only retries unfinished keys', () async {
    final legacy = <String, Object>{
      driveCredentialKey: 'synthetic drive',
      supabaseCredentialKey: 'synthetic session',
    };
    var locked = true;
    final wrapped = CloudCredentialMigration(destination);
    await wrapped.upgrade(
      (vault) => importCloudCredentials(
        vault: vault,
        values: legacy,
        remove: (key) async {
          if (locked && key == supabaseCredentialKey) {
            throw StateError('locked');
          }
          legacy.remove(key);
        },
      ),
    );
    expect(legacy.keys, [supabaseCredentialKey]);
    locked = false;
    await wrapped.retryPending();
    expect(legacy, isEmpty);
    expect(await destination.read(driveCredentialKey), 'synthetic drive');
    expect(await destination.read(supabaseCredentialKey), 'synthetic session');
  });
}
