import 'package:shared_preferences/shared_preferences.dart';

import '../domain/source.dart';

/// Persists pinned source IDs and the last-opened source ID so the Sources
/// hub's "Last Used" and "Pinned" sections survive app and server restarts.
final class SourcePinsStore {
  SourcePinsStore([this._preferences]);

  static const _pinsKey = 'sourcePins.v1';
  static const _lastUsedKey = 'sourceLastUsed.v1';

  final SharedPreferences? _preferences;
  bool _savingPins = false;
  bool _reloadPins = false;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  Future<Set<String>> loadPinned() async {
    try {
      return await _readPins(await _store());
    } catch (_) {
      return <String>{};
    }
  }

  Future<Set<String>> _readPins(SharedPreferences prefs) async {
    // SharedPreferences can cache a value even if its platform write fails.
    if (_reloadPins) {
      await prefs.reload();
      _reloadPins = false;
    }
    return (prefs.getStringList(_pinsKey) ?? const <String>[]).toSet();
  }

  Future<Set<String>> togglePin(String sourceId) async {
    if (_savingPins) throw const SourceFailure(SourceIssue.busy);
    _savingPins = true;
    try {
      final prefs = await _store();
      // Never use the display fallback as the base of a read-modify-write.
      final current = await _readPins(prefs);
      if (!current.remove(sourceId)) current.add(sourceId);
      if (!await prefs.setStringList(_pinsKey, current.toList()..sort())) {
        throw StateError('source.pins.save');
      }
      return current;
    } catch (error, stack) {
      _reloadPins = true;
      Error.throwWithStackTrace(
        SourceFailure(
          SourceIssue.settingsSave,
          operation: SourceOperation.writeSettings,
          cause: error,
        ),
        stack,
      );
    } finally {
      _savingPins = false;
    }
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
