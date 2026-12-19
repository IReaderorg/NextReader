import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/storage/data/cloud_sync_store.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';
import 'package:nextreader/platform/secure_vault.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FaultyVault implements SecureVault {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> replace(String key, String? value) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const driveKey = 'storage.googleDriveTokens.v1';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('a pre-SQLite OS copy cannot revive a signed-out account', () async {
    final legacy = <String, Object>{'flutter.$driveKey': 'stale'};
    await importCloudCredentials(
      vault: cloudVault,
      values: legacy,
      superseded: true,
      remove: (key) async {
        legacy.remove(key);
      },
    );
    expect(await cloudVault.read(driveKey), isNull);
    expect(legacy, isEmpty);
  });

  test('a late refresh cannot reconnect a disconnected device', () async {
    await cloudVault.replace(driveKey, 'original');
    await cloudVault.replace(driveKey, null);
    expect(
      await cloudVault.replaceIfUnchanged(driveKey, 'original', 'late'),
      isFalse,
    );
    expect(await cloudVault.read(driveKey), isNull);
  });

  test('unavailable vault never blocks the reader or resurrects a signed-out session', () async {
    final wrapped = CloudVault(PlatformVault('nextreader_cloud'));
    var locked = true;
    await wrapped.upgrade((vault) async {
      if (locked) throw StateError('locked');
      await vault.replace(driveKey, 'old');
    });
    await expectLater(wrapped.read(driveKey), throwsStateError);
    locked = false;
    await wrapped.replace(driveKey, null);
    expect(await wrapped.read(driveKey), isNull);
  });

  test('legacy migration verifies every write, retries and preserves newer secrets', () async {
    final legacy = <String, Object>{
      'flutter.$driveKey': 'stale',
      'flutter.$supabaseCredentialKey': 'old session',
      'flutter.setting': true,
    };
    Future<void> run(SecureVault vault) => importCloudCredentials(
      vault: vault,
      values: legacy,
      remove: (key) async {
        legacy.remove(key);
      },
    );
    await expectLater(run(_FaultyVault()), throwsStateError);
    expect(legacy.length, 3);
    await cloudVault.replace(driveKey, 'newer session');
    await run(cloudVault);
    await run(cloudVault);
    expect(await cloudVault.read(driveKey), 'newer session');
    expect(await cloudVault.read(supabaseCredentialKey), 'old session');
    expect(legacy, {'flutter.setting': true});
  });

  test(
    'Drive stores both tokens in the vault and removes them on disconnect',
    () async {
      final store = SharedPreferencesCloudSyncStore();
      final vault = PlatformVault('nextreader_cloud');
      await store.saveGoogleAccessToken(
        accessToken: 'access-one',
        refreshToken: 'refresh-one',
      );
      await store.saveGoogleAccessToken(accessToken: 'access-two');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(driveKey), isFalse);
      expect(
        prefs.getString('storage.cloudSync.v1'),
        isNot(contains('access-two')),
      );
      expect(jsonDecode((await vault.read(driveKey))!), {
        'accessToken': 'access-two',
        'refreshToken': 'refresh-one',
      });
      await SharedPreferencesCloudSyncStore().disconnectGoogleDrive();
      expect(await vault.read(driveKey), isNull);
    },
  );
}
