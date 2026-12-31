import 'package:shared_preferences/shared_preferences.dart';

import '../domain/video_quality_profile.dart';

/// Persists the user's preferred automatic video resolution cap.
final class VideoQualityStore {
  const VideoQualityStore();

  static const _key = 'omnira.video.quality_cap';

  Future<VideoQualityCap> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return VideoQualityCap.parse(prefs.getString(_key));
    } catch (_) {
      return VideoQualityCap.auto;
    }
  }

  Future<void> save(VideoQualityCap cap) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, cap.name);
    } catch (_) {}
  }
}
