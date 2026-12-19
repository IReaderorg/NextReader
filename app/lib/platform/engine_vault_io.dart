import 'dart:io';

import '../bridge/api_client_io.dart' as api;
import '../bridge/engine.dart';
import 'cloud_credentials.dart';
import 'domain/secure_vault.dart';
import 'secure_vault.dart';

NativeCloudVault? _primary;

/// Only the app's main library may claim pre-upgrade OS credentials.
void configureEngineVault() {
  final vault = NativeCloudVault(importPlatformCredentials: true);
  _primary = vault;
  cloudVault = CloudVault(vault);
}

Future<void> prepareCloudAccess(String db) async {
  final primary = _primary;
  if (primary != null && await primary._database.path == db) {
    await primary.prepare();
    await cloudVault.retryPending();
  } else if (!Platform.isWindows) {
    await NativeCloudVault(database: db).prepare();
  }
}

/// Windows uses DPAPI in Rust. On other native platforms the OS plugin
/// holds one key per library. Only that key and one-time legacy imports
/// cross the platform channel. Stored Drive tokens are never read back.
final class NativeCloudVault implements ImportingVault {
  NativeCloudVault({
    String? database,
    ConditionalVault? device,
    this.importPlatformCredentials = false,
  }) : _database = EngineDatabase(database),
       _device = device ?? PlatformVault('nextreader_cloud');

  final EngineDatabase _database;
  final ConditionalVault _device;
  final bool importPlatformCredentials;
  Future<String>? _opening;

  Future<String> prepare() async {
    final current = _opening ??= _open();
    try {
      return await current;
    } catch (_, stack) {
      if (identical(current, _opening)) _opening = null;
      Error.throwWithStackTrace(StateError('cloud.storage'), stack);
    }
  }

  Future<String> _open() async {
    final db = await _database.path;
    if (Platform.isWindows) return db;
    final slot = await api.deviceVaultSlot(db: db);
    final alias = 'device.v1.$slot';
    var key = await _device.read(alias);
    if (key == null) {
      final candidate = await api.deviceVaultCreate(db: db);
      await _device.replaceIfUnchanged(alias, null, candidate);
      key = await _device.read(alias);
      if (key == null) throw StateError('cloud.storage');
    }
    await api.deviceVaultUnlock(db: db, encoded: key);
    if (importPlatformCredentials) {
      for (final name in cloudCredentialKeys) {
        final original = await _device.read(name);
        if (original == null) continue;
        if (original.isNotEmpty) {
          await api.importCloudCredential(db: db, key: name, value: original);
        }
        if (!await _device.replaceIfUnchanged(name, original, null)) {
          throw StateError('cloud.storage');
        }
      }
    }
    return db;
  }

  @override
  Future<String?> read(String key) async =>
      api.cloudCredentialRead(db: await prepare(), key: key);

  @override
  Future<void> replace(String key, String? value) async =>
      api.cloudCredentialReplace(db: await prepare(), key: key, value: value);

  @override
  Future<bool> replaceIfUnchanged(
    String key,
    String? expected,
    String? value,
  ) async => api.cloudReplaceIfUnchanged(
    db: await prepare(),
    key: key,
    expected: expected,
    value: value,
  );

  @override
  Future<void> importLegacy(String key, String value) async =>
      api.importCloudCredential(db: await prepare(), key: key, value: value);
}
