import 'package:shared_preferences/shared_preferences.dart';

import '../domain/video_quality_profile.dart';

/// Persists automatic video playback preferences (quality ceiling, preferred
/// subtitle language, hardware decoding toggle, and software audio boost).
final class VideoQualityStore {
  const VideoQualityStore();

  static const _qualityKey = 'omnira.video.quality_cap';
  static const _subtitleLangKey = 'omnira.video.subtitle_lang';
  static const _hwDecKey = 'omnira.video.hw_dec';
  static const _audioBoostKey = 'omnira.video.audio_boost';
  static const _autoSkipIntroKey = 'omnira.video.auto_skip_intro';
  static const _playerBackendKey = 'omnira.video.player_backend';

  Future<VideoQualityCap> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return VideoQualityCap.parse(prefs.getString(_qualityKey));
    } catch (_) {
      return VideoQualityCap.auto;
    }
  }

  Future<void> save(VideoQualityCap cap) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_qualityKey, cap.name);
    } catch (_) {}
  }

  Future<String?> loadPreferredSubtitleLanguage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = prefs.getString(_subtitleLangKey)?.trim().toLowerCase();
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      return null;
    }
  }

  Future<void> savePreferredSubtitleLanguage(String? code) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final clean = code?.trim().toLowerCase();
      if (clean == null || clean.isEmpty) {
        await prefs.remove(_subtitleLangKey);
      } else {
        await prefs.setString(_subtitleLangKey, clean);
      }
    } catch (_) {}
  }

  Future<bool> loadHardwareDecoding() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_hwDecKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> saveHardwareDecoding(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_hwDecKey, enabled);
    } catch (_) {}
  }

  Future<int> loadAudioBoost() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getInt(_audioBoostKey) ?? 100).clamp(100, 200);
    } catch (_) {
      return 100;
    }
  }

  Future<void> saveAudioBoost(int percent) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_audioBoostKey, percent.clamp(100, 200));
    } catch (_) {}
  }

  Future<bool> loadAutoSkipIntro() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_autoSkipIntroKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> saveAutoSkipIntro(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_autoSkipIntroKey, enabled);
    } catch (_) {}
  }

  Future<VideoPlayerBackend> loadPlayerBackend() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return VideoPlayerBackend.parse(prefs.getString(_playerBackendKey));
    } catch (_) {
      return VideoPlayerBackend.native;
    }
  }

  Future<void> savePlayerBackend(VideoPlayerBackend backend) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_playerBackendKey, backend.name);
    } catch (_) {}
  }
}
