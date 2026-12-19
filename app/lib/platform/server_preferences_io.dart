import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../bridge/engine_io.dart';
import '../bridge/generated/api.dart' as api;
import '../bridge/platform_paths_io.dart';
import 'cloud_credentials.dart';
import 'windows_cloud_vault.dart';

/// Registers the Rust SQLite-backed preferences store (`app_kv` table inside
/// `library.sqlite3`) on native platforms (Windows/Android), transparently
/// migrating any existing OS SharedPreferences entries on first read so all
/// reviews, category rules, sync config, cloud sync state, TTS profiles, and
/// reader settings live in the same SQLite database as books & chapters.
void configureServerPreferences() {
  final legacy = SharedPreferencesStorePlatform.instance;
  if (legacy is SqlitePreferencesStore) return;
  if (Platform.isWindows) cloudVault = CloudVault(WindowsCloudVault());
  SharedPreferencesStorePlatform.instance = SqlitePreferencesStore(legacy);
}

final class SqlitePreferencesStore extends SharedPreferencesStorePlatform {
  SqlitePreferencesStore(this._legacy);

  static const _defaultPrefix = 'flutter.';

  final SharedPreferencesStorePlatform _legacy;
  Future<String?>? _dbFuture;
  Future<void>? _migration;

  Future<String?> _db() => _dbFuture ??= () async {
    try {
      await ensureEngine();
      return await libraryDatabasePath();
    } catch (_) {
      return null;
    }
  }();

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
    List<String> _ => 'StringList',
    List<Object?> _ => 'StringList',
    _ => 'String',
  };

  Future<void> _ensureMigrated(String db) async {
    final current = _migration ??= _migrate(db);
    try {
      await current;
    } catch (_) {
      if (identical(_migration, current)) _migration = null;
      rethrow;
    }
  }

  Future<void> _migrate(String db) async {
    final existing = await api.kvGetAll(db: db);
    await cloudVault.upgrade(
      (vault) => importCloudCredentials(
        vault: vault,
        values: {
          for (final entry in existing)
            if (isCloudCredential(entry.key))
              entry.key: jsonDecode(entry.valueJson) as Object,
        },
        remove: (key) => api.kvRemove(db: db, key: key),
      ),
    );
    final Map<String, Object> legacyValues;
    try {
      legacyValues = await _legacy.getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: '')),
      );
    } catch (_) {
      // The old plugin can be unavailable even when SQLite is healthy.
      return;
    }
    await _importLegacyCredentials(
      legacyValues,
      superseded: existing.isNotEmpty,
    );
    if (existing.isNotEmpty) return;
    for (final entry in legacyValues.entries) {
      if (isCloudCredential(entry.key)) continue;
      await api.kvSet(
        db: db,
        key: entry.key,
        valueType: _inferType(entry.value),
        valueJson: jsonEncode(entry.value),
      );
    }
  }

  Future<void> _importLegacyCredentials(
    Map<String, Object> values, {
    bool superseded = false,
  }) => cloudVault.upgrade(
    (vault) => importCloudCredentials(
      vault: vault,
      superseded: superseded,
      values: values,
      remove: (key) async {
        if (!await _legacy.remove(key)) {
          throw StateError('Could not clear a legacy credential.');
        }
      },
    ),
  );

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
    final db = await _db();
    if (db == null) {
      final legacy = await _legacy.getAllWithParameters(parameters);
      await _importLegacyCredentials(legacy);
      return Map.of(legacy)..removeWhere((key, _) => isCloudCredential(key));
    }
    await _ensureMigrated(db);
    final entries = await api.kvGetAll(db: db);
    final filter = parameters.filter;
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
    if (db == null) return _legacy.setValue(valueType, key, value);
    await _ensureMigrated(db);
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
    if (db == null) return _legacy.remove(key);
    await _ensureMigrated(db);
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
    if (db == null) {
      final legacy = await getAllWithParameters(
        GetAllParameters(filter: parameters.filter),
      );
      for (final key in legacy.keys) {
        if (!await _legacy.remove(key)) return false;
      }
      return true;
    }
    await _ensureMigrated(db);
    final filter = parameters.filter;
    await api.kvClear(
      db: db,
      prefix: filter.prefix,
      allowList: [
        for (final entry in await api.kvGetAll(db: db))
          if (!isCloudCredential(entry.key) &&
              (filter.allowList == null ||
                  filter.allowList!.contains(entry.key)))
            entry.key,
      ],
    );
    return true;
  }
}
