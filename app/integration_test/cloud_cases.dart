import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/library.dart'
    show BackupNoticeKind;
import 'package:nextreader/features/storage/data/cloud_sync_store.dart';
import 'package:nextreader/features/storage/domain/cloud_sync.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/platform/engine_vault_io.dart';
import 'package:nextreader/platform/secure_vault.dart';

void cloudTests() {
  group('Engine cloud accounts', () {
    late Directory root;
    late NativeLibrary library;
    late String db;
    late EngineCloudSyncStore store;

    Future<String> libraryPath(String name) async {
      final path = '${root.path}/$name.sqlite3';
      final owner = NativeLibrary(database: path);
      addTearDown(owner.releaseIdleConnections);
      await NativeCloudVault(database: path).prepare();
      if (!Platform.isWindows) {
        final alias = 'device.v1.${await api.deviceVaultSlot(db: path)}';
        addTearDown(
          () => PlatformVault('nextreader_cloud').replace(alias, null),
        );
      }
      return path;
    }

    setUp(() async {
      root = await Directory.systemTemp.createTemp('nextreader-cloud-');
      addTearDown(() => root.delete(recursive: true));
      db = await libraryPath('local');
      library = NativeLibrary(database: db);
      store = EngineCloudSyncStore(database: db);
    });

    testWidgets('Drive tokens stay encrypted, local and revocable', (_) async {
      final first = await store.load();
      final configured = await store.configureDrive(
        first.revision,
        'synthetic-client',
        'Test Drive',
      );
      final connected = await store.saveToken(
        configured.revision,
        'secret-first',
        refreshToken: 'secret-refresh',
      );
      expect(connected.drive.connected, isTrue);
      expect(connected.drive.hasRefreshToken, isTrue);
      expect(
        latin1.decode(await File(db).readAsBytes()),
        isNot(contains('secret-first')),
      );
      await expectLater(
        store.disconnect(configured.revision),
        throwsA(isA<CloudException>()),
      );
      final updated = await store.saveToken(
        connected.revision,
        'secret-second',
      );
      // A new manual token can belong to a different Google account.
      expect(updated.drive.hasRefreshToken, isFalse);
      await library.releaseIdleConnections();
      expect(
        latin1.decode(await File(db).readAsBytes()),
        isNot(contains('secret-')),
      );
      final another = EngineCloudSyncStore(database: db);
      final reopened = await another.load();
      expect(reopened.drive.hasAccessToken, isTrue);
      final signedOut = await another.disconnect(reopened.revision);
      expect(signedOut.drive.connected, isFalse);
      await api.importCloudCredential(
        db: db,
        key: driveCredentialKey,
        value: '{"accessToken":"obsolete"}',
      );
      expect((await another.load()).drive.connected, isFalse);
      await expectLater(another.listBackups(), throwsA(isA<CloudException>()));
    });

    testWidgets('backup imports only the explicit conflict preference', (
      _,
    ) async {
      final first = await store.load();
      final selected = await store.setStrategy(
        first.revision,
        CloudStrategy.keepLocal,
      );
      final withDevice = await store.registerDevice(
        selected.revision,
        'Test tablet',
        'android',
      );
      await store.saveToken(withDevice.revision, 'secret-sample');
      final archive = File('${root.path}/test.nrb');
      await archive.writeAsBytes(await library.backupBytes());
      final target = await libraryPath('other');
      await NativeLibrary(database: target)
          .restorePath(archive.path, (report) async {
            expect(
              report.warnings,
              contains((kind: BackupNoticeKind.cloudStrategy, count: 1)),
            );
            return true;
          });
      final restored = await EngineCloudSyncStore(database: target).load();
      expect(restored.strategy, CloudStrategy.keepLocal);
      expect(restored.drive.connected, isFalse);
      expect(restored.devices.single.isCurrent, isTrue);
      expect(restored.queue, isEmpty);
    });

    testWidgets(
      'a lost OS key cannot be replaced, migration retries on recovery',
      (_) async {
        final os = PlatformVault('nextreader_cloud');
        final alias = 'device.v1.${await api.deviceVaultSlot(db: db)}';
        final key = await os.read(alias);
        expect(key, isNotNull);
        final vault = NativeCloudVault(database: db);
        await vault.importLegacy(
          driveCredentialKey,
          '{"accessToken":"recovered-sample"}',
        );
        final old = await os.read(alias);
        await os.replace(alias, null);
        final reopened = NativeCloudVault(database: db);
        await expectLater(reopened.prepare(), throwsStateError);
        expect(await os.read(alias), isNull);
        await os.replace(alias, 'unreadable');
        await expectLater(reopened.prepare(), throwsStateError);
        expect(await os.read(alias), 'unreadable');
        await os.replace(alias, old);
        await reopened.prepare();
        expect((await store.load()).drive.hasAccessToken, isTrue);
        expect(old, key);
      },
      skip: Platform.isWindows,
    );
  });
}
