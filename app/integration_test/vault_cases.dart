import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/storage/data/cloud_sync_store.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';
import 'package:nextreader/platform/secure_vault_io.dart';
import 'package:nextreader/platform/engine_vault_io.dart';

class _TestVault implements SecureVault, ImportingVault {
  @override
  Future<void> importLegacy(String key, String value) async {
    if (await read(key) == null) await replace(key, value);
    if (await read(key) != value) throw StateError('Test vault did not save');
  }

  final _vault = PlatformVault('integration_cloud_$pid');

  @override
  Future<String?> read(String key) => _vault.read('integration.$pid.$key');

  @override
  Future<void> replace(String key, String? value) =>
      _vault.replace('integration.$pid.$key', value);
}

void vaultTests() {
  testWidgets(
    'Android securely claims a device key and rejects a stale write after deletion',
    (tester) async {
      final namespace = 'integration_cloud_$pid';
      final vault = PlatformVault(namespace);
      final reopened = PlatformVault(namespace);
      const key = supabaseCredentialKey;
      const session = 'synthetic migration session';
      addTearDown(() => vault.replace(key, null));
      await vault.replace(key, null);
      expect(await vault.replaceIfUnchanged(key, null, session), isTrue);
      expect(await reopened.read(key), session);
      expect(
        await reopened.replaceIfUnchanged(key, session, 'refreshed'),
        isTrue,
      );
      await vault.replace(key, null);
      expect(
        await reopened.replaceIfUnchanged(key, 'refreshed', 'late'),
        isFalse,
      );
      expect(await vault.read(key), isNull);
    },
    skip: !Platform.isAndroid,
  );

  testWidgets(
    'Windows encrypted cloud rows survive restart and honor sign-out',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp(
        'nextreader-credentials-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final db = '${dir.path}/library.sqlite3';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      final vault = NativeCloudVault(database: db);
      const key = driveCredentialKey;
      const sample = '{"accessToken":"mock-disposable-token"}';
      await vault.importLegacy(key, sample);
      await library.releaseIdleConnections();
      final reopened = NativeCloudVault(database: db);
      final store = EngineCloudSyncStore(database: db);
      final state = await store.load();
      expect(state.drive.hasAccessToken, isTrue);
      expect(
        latin1.decode(await File(db).readAsBytes()),
        isNot(contains('mock-disposable-token')),
      );
      await store.disconnect(state.revision);
      await reopened.importLegacy(key, sample);
      expect((await store.load()).drive.hasAccessToken, isFalse);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'Windows vault migrates, replaces and deletes an encrypted credential',
    (tester) async {
      // Fail before calling the vault if Flutter stops building the test runner.
      const runner = MethodChannel('dev.nextreader.app/display');
      final path = await runner.invokeMethod<String>('integrationVaultPath');
      expect(path, isNotNull);
      final file = File(path!);
      expect(
        await FileSystemEntity.identical(
          file.parent.path,
          Directory.systemTemp.path,
        ),
        isTrue,
      );
      expect(await file.exists(), isFalse);

      const key = driveCredentialKey;
      final vault = _TestVault();
      expect(await vault.read(key), isNull);
      addTearDown(() => vault.replace(key, null));

      const first = 'synthetic-credential-first';
      const second = 'synthetic-credential-replaced';
      final legacy = <String, Object>{'flutter.$key': first};
      await importCloudCredentials(
        vault: vault,
        values: legacy,
        remove: (oldKey) async {
          expect(await _TestVault().read(key), first);
          legacy.remove(oldKey);
        },
      );
      expect(legacy, isEmpty);
      expect(await _TestVault().read(key), first);
      final encrypted = latin1.decode(await file.readAsBytes());
      expect(encrypted, isNot(contains(first)));
      expect(encrypted, isNot(contains(key)));

      await vault.replace(key, second);
      final reopened = _TestVault();
      expect(await reopened.read(key), second);
      await reopened.replace(key, null);
      expect(await _TestVault().read(key), isNull);
      expect(await file.exists(), isFalse);
    },
    skip: !Platform.isWindows,
  );
}
