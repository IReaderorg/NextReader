import 'dart:convert';
import 'dart:io' show Platform;

import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../bridge/api_client_io.dart' as api;
import '../bridge/engine.dart';
import '../bridge/generated/data/kv.dart' show KvEntry;
import 'cloud_credentials.dart';
import 'domain/secure_vault.dart' show DesktopProfileUnavailable;
import 'engine_vault_io.dart';

/// Migrate the native OS snapshot once, after SQLite establishes whether
/// this installation already has settings or a signed-out cloud account.
void configureServerPreferences() {
  final legacy = SharedPreferencesStorePlatform.instance;
  if (legacy is SqlitePreferencesStore) return;
  SharedPreferencesStorePlatform.instance = SqlitePreferencesStore(
    legacy,
    credentials: configureEngineVault(),
  );
}

final class SqlitePreferencesStore extends SharedPreferencesStorePlatform {
  SqlitePreferencesStore(
    this._legacy, {
    EngineDatabase? database,
    required this._credentials,
  }) : _database = database ?? EngineDatabase(),
       _claimDesktop = database == null && Platform.isWindows;

  static const _defaultPrefix = 'flutter.';

  final SharedPreferencesStorePlatform _legacy;
  final EngineDatabase _database;
  final CloudCredentialMigration _credentials;
  Future<void>? _migration;
  bool _originRecorded = false;
  bool _claimDesktop;

  Future<String?> _db({bool retry = false}) async {
    try {
      return await _database.path;
    } catch (_) {
      // SharedPreferences caches its initial read. Give a transient startup
      // failure one retry. A later access can also retry via EngineDatabase.
      // Never use the OS snapshot until we know if SQLite superseded it.
      if (retry) return _db();
      return null;
    }
  }

  Object? _decodeValue(String valueType, String valueJson) {
    try {
      final raw = jsonDecode(valueJson);
      return switch (valueType) {
        'Bool' => raw is bool ? raw : null,
        'Int' => raw is num ? raw.toInt() : null,
        'Double' => raw is num ? raw.toDouble() : null,
        'String' => raw is String ? raw : null,
        'StringList' =>
          raw is List ? raw.whereType<String>().toList(growable: false) : null,
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  String _inferType(Object value) => switch (value) {
    bool _ => 'Bool',
    int _ => 'Int',
    double _ => 'Double',
    String _ => 'String',
    List<Object?> _ => 'StringList',
    _ => throw const FormatException('Unsupported preference type.'),
  };

  Future<bool> _ensureMigrated(
    String db, {
    void Function(List<KvEntry>)? initialRead,
  }) async {
    final current = _migration ??= _migrate(db, initialRead);
    try {
      await current;
      return true;
    } catch (_) {
      // A locked keystore, malformed legacy value or unavailable OS plugin
      // must not hide existing SQLite records. Retry before the next access.
      if (identical(_migration, current)) _migration = null;
      return false;
    }
  }

  Future<void> _migrate(
    String db,
    void Function(List<KvEntry>)? initialRead,
  ) async {
    if (initialRead != null) {
      final existing = await api.kvNativeInitial(db: db);
      if (existing != null) {
        initialRead(existing);
        return;
      }
    } else if (await api.kvNativeImported(db: db)) {
      return;
    }
    // An unrelated setting may be saved while a credential is blocked.
    // Only the database state before the first attempt can supersede it.
    final previouslyActive = await api.kvNativePreviouslyActive(db: db);
    _originRecorded = true;
    await _credentials.retryPending();
    final existingSecrets = [
      for (final entry in await api.kvGetAll(db: db))
        if (isCloudCredential(entry.key)) entry,
    ];
    if (existingSecrets.isNotEmpty) {
      await _credentials.upgrade(
        (vault) => importCloudCredentials(
          vault: vault,
          values: {
            for (final entry in existingSecrets)
              entry.key: jsonDecode(entry.valueJson) as Object,
          },
          remove: (key) => api.kvRemove(db: db, key: key),
        ),
      );
      await _credentials.retryPending();
    }
    final legacyValues = await _legacy.getAllWithParameters(
      GetAllParameters(filter: PreferencesFilter(prefix: '')),
    );
    await _importLegacyCredentials(legacyValues, superseded: previouslyActive);
    // Only record completion after the secure data is safe. A restart can
    // then skip the OS store even after every ordinary setting was cleared.
    await _credentials.retryPending();
    await api.kvImport(
      db: db,
      entries: [
        for (final entry in legacyValues.entries)
          if (!isCloudCredential(entry.key))
            KvEntry(
              key: entry.key,
              valueType: _inferType(entry.value),
              valueJson: jsonEncode(entry.value),
            ),
      ],
    );
  }

  Future<void> _importLegacyCredentials(
    Map<String, Object> values, {
    required bool superseded,
  }) async {
    // A blocked vault may hold on to a retry. Keep unrelated books, reviews
    // and settings out of that closure.
    final secrets = {
      for (final entry in values.entries)
        if (isCloudCredential(entry.key)) entry.key: entry.value,
    };
    if (secrets.isEmpty) return;
    await _credentials.upgrade(
      (vault) => importCloudCredentials(
        vault: vault,
        superseded: superseded,
        values: secrets,
        remove: (key) async {
          if (!await _legacy.remove(key)) {
            throw StateError('Could not clear a legacy credential.');
          }
        },
      ),
    );
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  @Deprecated('Use getAllWithParameters instead')
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final db = await _db(retry: true);
    // Returning an empty map here would cache defaults for the entire session.
    if (db == null) throw StateError('profile.storage');
    // Do this outside best-effort migration. A different launcher's active
    // profile or protected vault must never look like an empty installation.
    if (_claimDesktop) {
      try {
        await api.deviceVaultClaimProfile(db: db);
        _claimDesktop = false;
      } catch (error) {
        if (error == 'profile.dualPin') {
          throw DesktopProfileUnavailable(
            unlock: (secret) async {
              if (!await api.deviceVaultUnlockProfile(db: db, secret: secret)) {
                return null;
              }
              return () {
                _claimDesktop = false;
              };
            },
          );
        }
        throw const DesktopProfileUnavailable();
      }
    }
    final filter = parameters.filter;
    // Only the first default-prefix read can consume this snapshot. Concurrent
    // callers, retries and reloads must see writes made after migration.
    List<KvEntry>? initial;
    await _ensureMigrated(
      db,
      initialRead: filter.prefix == _defaultPrefix
          ? (values) => initial = values
          : null,
    );
    final entries = initial ?? await api.kvGetAll(db: db);
    final allow = filter.allowList;
    final out = <String, Object>{};
    for (final entry in entries) {
      if (isCloudCredential(entry.key)) continue;
      if (!entry.key.startsWith(filter.prefix)) continue;
      if (allow != null && !allow.contains(entry.key)) continue;
      final decoded = _decodeValue(entry.valueType, entry.valueJson);
      if (decoded != null) out[entry.key] = decoded;
    }
    return out;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (isCloudCredential(key)) {
      throw ArgumentError('Credentials must be stored in the secure vault.');
    }
    final db = await _db();
    if (db == null) return false;
    if (!await _ensureMigrated(db) && !_originRecorded) return false;
    await api.kvSet(
      db: db,
      key: key,
      valueType: valueType,
      valueJson: jsonEncode(value),
    );
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    if (isCloudCredential(key)) {
      throw ArgumentError('Credentials must be removed from the secure vault.');
    }
    final db = await _db();
    if (db == null) return false;
    if (!await _ensureMigrated(db)) return false;
    await api.kvRemove(db: db, key: key);
    return true;
  }

  @override
  Future<bool> clear() => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  @Deprecated('Use clearWithParameters instead')
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final db = await _db();
    if (db == null) return false;
    if (!await _ensureMigrated(db)) return false;
    final filter = parameters.filter;
    final keys =
        filter.allowList ??
        (await api.kvGetAll(db: db)).map((entry) => entry.key);
    await api.kvClear(
      db: db,
      prefix: filter.prefix,
      allowList: [
        for (final key in keys)
          if (key.startsWith(filter.prefix) && !isCloudCredential(key)) key,
      ],
    );
    return true;
  }
}
