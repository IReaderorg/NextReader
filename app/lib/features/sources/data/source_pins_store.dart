import 'package:shared_preferences/shared_preferences.dart';

/// Persists pinned source IDs and the last-opened source ID so the Sources
/// hub's "Last Used" and "Pinned" sections survive app and server restarts.
final class SourcePinsStore {
  SourcePinsStore([this._preferences]);

  static const _pinsKey = 'sourcePins.v1';
  static const _lastUsedKey = 'sourceLastUsed.v1';

  final SharedPreferences? _preferences;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  Future<Set<String>> loadPinned() async {
    try {
      final prefs = await _store();
      return (prefs.getStringList(_pinsKey) ?? const <String>[]).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  Future<Set<String>> togglePin(String sourceId) async {
    final current = await loadPinned();
    if (!current.remove(sourceId)) {
      current.add(sourceId);
    }
    try {
      final prefs = await _store();
      await prefs.setStringList(_pinsKey, current.toList()..sort());
    } catch (_) {
      // Keep the updated set in memory even if preference write fails.
    }
    return current;
  }

  Future<String?> loadLastUsed() async {
    try {
      final prefs = await _store();
      final value = prefs.getString(_lastUsedKey);
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      return null;
    }
  }

  Future<void> recordLastUsed(String sourceId) async {
    try {
      final prefs = await _store();
      await prefs.setString(_lastUsedKey, sourceId);
    } catch (_) {
      // Non-critical UI convenience preference.
    }
  }
}

final sourcePins = SourcePinsStore();
