import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/audio_studio.dart';

/// Persists Audio Studio neural TTS profiles under `audioStudioProfiles.v1`
/// in SharedPreferences (backed by `preferences.json` on nextreader-server).
final class SharedPreferencesAudioStudioStore implements AudioStudioStore {
  SharedPreferencesAudioStudioStore([this._preferences]);

  static const _profilesKey = 'audioStudioProfiles.v1';
  static const _activeKey = 'audioStudioActive.v1';
  final SharedPreferences? _preferences;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  @override
  Future<List<AudioEngineProfile>> loadProfiles() async {
    try {
      final prefs = await _store();
      final raw = prefs.getString(_profilesKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [for (final item in decoded) ?AudioEngineProfile.fromJson(item)];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _write(List<AudioEngineProfile> profiles) async {
    final prefs = await _store();
    await prefs.setString(
      _profilesKey,
      jsonEncode([for (final p in profiles) p.toJson()]),
    );
  }

  @override
  Future<void> saveProfile(AudioEngineProfile profile) async {
    final list = List<AudioEngineProfile>.of(await loadProfiles());
    final index = list.indexWhere((p) => p.id == profile.id);
    if (index >= 0) {
      list[index] = profile;
    } else {
      list.add(profile);
    }
    await _write(list);
  }

  @override
  Future<void> deleteProfile(String id) async {
    final list = List<AudioEngineProfile>.of(await loadProfiles())
      ..removeWhere((p) => p.id == id);
    await _write(list);
    if (await activeProfileId() == id) {
      await setActiveProfileId(null);
    }
  }

  @override
  Future<String?> activeProfileId() async {
    try {
      final prefs = await _store();
      final id = prefs.getString(_activeKey);
      return (id == null || id.isEmpty) ? null : id;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setActiveProfileId(String? id) async {
    final prefs = await _store();
    if (id == null || id.isEmpty) {
      await prefs.remove(_activeKey);
    } else {
      await prefs.setString(_activeKey, id);
    }
  }
}
