import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/sync_config.dart';

/// Persists Sync & Cloud Backup settings under `syncConfig.v1` in
/// SharedPreferences (backed by `preferences.json` on nextreader-server).
final class SharedPreferencesSyncConfigStore implements SyncConfigStore {
  SharedPreferencesSyncConfigStore([this._preferences]);

  static const _key = 'syncConfig.v1';
  final SharedPreferences? _preferences;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  @override
  Future<SyncConfig> load() async {
    try {
      final prefs = await _store();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return const SyncConfig();
      return SyncConfig.fromJson(jsonDecode(raw));
    } catch (_) {
      return const SyncConfig();
    }
  }

  @override
  Future<void> save(SyncConfig config) async {
    final prefs = await _store();
    await prefs.setString(_key, jsonEncode(config.toJson()));
  }
}
