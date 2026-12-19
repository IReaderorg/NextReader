import 'dart:io';

import '../bridge/api_client_io.dart' as api;
import '../bridge/engine.dart';
import '../bridge/wire.dart' as wire;
import 'cloud_credentials.dart';
import 'domain/secure_vault.dart';
import 'secure_vault.dart';

NativeCloudVault? _primary;
LegacyTrackerVault? _legacyTrackers;

/// Only the app's main library may claim pre-upgrade OS credentials.
void configureEngineVault() {
  final vault = NativeCloudVault(importPlatformCredentials: true);
  _primary = vault;
  _legacyTrackers = LegacyTrackerVault(PlatformVault('nextreader_tracking'));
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

/// Only migrate the primary library. Temporary and preview databases never
/// claim credentials that were written before library-scoped vaults existed.
Future<void> prepareTrackingAccess(String db) async {
  final primary = _primary;
  if (primary != null && await primary._database.path == db) {
    await primary._deviceKey();
    await _legacyTrackers?.migrate(
      (tracker, legacy) =>
          api.trackingImport(db: db, tracker: tracker, legacy: legacy),
    );
  } else if (!Platform.isWindows) {
    await NativeCloudVault(database: db)._deviceKey();
  }
}

/// Coalesce simultaneous callers. Keep damaged entries for recovery, and
/// retry them after a repair or disconnect. A concurrent OS update wins.
final class LegacyTrackerVault {
  LegacyTrackerVault(this._vault);
  final ConditionalVault _vault;
  Future<void>? _pending;
  bool _complete = false;

  Future<void> migrate(
    Future<bool> Function(wire.Tracker, String) importLegacy,
  ) async {
    if (_complete) return;
    final current = _pending ??= _migrate(importLegacy);
    try {
      await current;
    } finally {
      if (identical(current, _pending)) _pending = null;
    }
  }

  Future<void> _migrate(
    Future<bool> Function(wire.Tracker, String) importLegacy,
  ) async {
    var pending = false;
    for (final tracker in wire.Tracker.values) {
      final key = 'nextreader.tracking.v1.${tracker.name}';
      final raw = await _vault.read(key);
      if (raw == null) continue;
      if (!await importLegacy(tracker, raw)) {
        pending = true;
        continue;
      }
      if (!await _vault.replaceIfUnchanged(key, raw, null)) {
        throw StateError('tracking.stale');
      }
    }
    _complete = !pending;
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
  Future<String>? _unlocking;

  Future<String> prepare() async {
    final current = _opening ??= _open();
    try {
      return await current;
    } catch (_, stack) {
      if (identical(current, _opening)) _opening = null;
      Error.throwWithStackTrace(StateError('cloud.storage'), stack);
    }
  }

  Future<String> _deviceKey() async {
    final current = _unlocking ??= _unlock();
    try {
      return await current;
    } catch (_, stack) {
      if (identical(_unlocking, current)) _unlocking = null;
      Error.throwWithStackTrace(StateError('vault.storage'), stack);
    }
  }

  Future<String> _unlock() async {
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
    return db;
  }

  Future<String> _open() async {
    final db = await _deviceKey();
    if (importPlatformCredentials && !Platform.isWindows) {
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
