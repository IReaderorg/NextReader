import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';
import 'package:nextreader/platform/secure_vault.dart';
import 'package:nextreader/platform/windows_cloud_vault.dart';

class _TestVault implements SecureVault {
  final _vault = PlatformVault('integration_cloud_$pid');

  @override
  Future<String?> read(String key) => _vault.read('integration.$pid.$key');

  @override
  Future<void> replace(String key, String? value) =>
      _vault.replace('integration.$pid.$key', value);
}

void vaultTests() {
  testWidgets(
    'Android migrates secrets once and rejects a refresh after sign-out',
    (tester) async {
      final namespace = 'integration_cloud_$pid';
      final vault = PlatformVault(namespace);
      final reopened = PlatformVault(namespace);
      const key = supabaseCredentialKey;
      const session = 'synthetic migration session';
      final legacy = <String, Object>{'flutter.$key': session};
      addTearDown(() => vault.replace(key, null));
      await vault.replace(key, null);
      await importCloudCredentials(
        vault: vault,
        values: legacy,
        remove: (oldKey) async {
          expect(await reopened.read(key), session);
          legacy.remove(oldKey);
        },
      );
      expect(legacy, isEmpty);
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
      final vault = WindowsCloudVault(database: db);
      const key = supabaseCredentialKey;
      const sample = 'synthetic session for a disposable library';
      await vault.importLegacy(key, sample);
      await library.releaseIdleConnections();
      final reopened = WindowsCloudVault(database: db);
      expect(await reopened.read(key), sample);
      expect(
        latin1.decode(await File(db).readAsBytes()),
        isNot(contains(sample)),
      );
      expect(await reopened.replaceIfUnchanged(key, sample, 'renewed'), isTrue);
      await vault.replace(key, null);
      await reopened.importLegacy(key, sample);
      expect(
        await reopened.replaceIfUnchanged(key, 'renewed', 'late'),
        isFalse,
      );
      expect(await vault.read(key), isNull);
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
