import '../../sources/domain/source_video.dart';

/// User-selected resolution ceiling for automatic stream picking.
enum VideoQualityCap {
  auto(0, 'Auto'),
  uhd4k(2160, '4K'),
  fhd1080(1080, '1080p'),
  hd720(720, '720p'),
  sd480(480, '480p');

  const VideoQualityCap(this.maxPixels, this.shortLabel);
  final int maxPixels;
  final String shortLabel;

  static VideoQualityCap parse(String? raw) {
    for (final cap in values) {
      if (cap.name == raw) return cap;
    }
    return VideoQualityCap.auto;
  }
}

/// Rolling per-host failure circuit breaker so dead or throttling streaming
/// mirrors are automatically deprioritized across episodes for 10 minutes.
final class VideoHostHealth {
  VideoHostHealth._();

  static const _cooldown = Duration(minutes: 10);
  static final _failures = <String, ({int count, DateTime at})>{};

  static String _key(String host) => host.trim().toLowerCase();

  static void recordFailure(String host) {
    final k = _key(host);
    if (k.isEmpty) return;
    final now = DateTime.now();
    final prev = _failures[k];
    final count =
        prev != null && now.difference(prev.at) < _cooldown ? prev.count + 1 : 1;
    _failures[k] = (count: count, at: now);
  }

  static void recordSuccess(String host) {
    final k = _key(host);
    if (k.isNotEmpty) _failures.remove(k);
  }

  static int penalty(String host) {
    final k = _key(host);
    final entry = _failures[k];
    if (entry == null) return 0;
    if (DateTime.now().difference(entry.at) >= _cooldown) {
      _failures.remove(k);
      return 0;
    }
    return entry.count >= 2 ? -25000 : -5000;
  }

  static void resetForTesting() => _failures.clear();
}

/// Ranks playable streams according to the user's [cap] and optional preferred
/// audio/stream [language], putting streams within the cap first (highest
/// resolution first), followed by streams exceeding the cap (closest to cap
/// first) so playback never fails just because only 4K or only 480p exists.
List<PlaybackEdition> rankVideoStreams(
  Iterable<PlaybackEdition> streams, {
  VideoQualityCap cap = VideoQualityCap.auto,
  String? preferredLanguage,
}) {
  final list = [
    for (final item in streams)
      if (!item.deferred && item.host.isNotEmpty) item,
  ];
  final lang = preferredLanguage?.trim().toLowerCase();

  int score(PlaybackEdition item) {
    final res = item.resolution ?? 0;
    var points = VideoHostHealth.penalty(item.host);
    if (lang != null &&
        lang.isNotEmpty &&
        (item.language?.trim().toLowerCase() == lang)) {
      points += 50000;
    }
    if (cap == VideoQualityCap.auto) {
      // Auto prefers highest quality (4K -> 1080p -> 720p -> SD).
      points += res > 0 ? res : 500;
    } else if (res > 0 && res <= cap.maxPixels) {
      // Within user's ceiling: strongly prefer highest resolution under cap.
      points += 20000 + res;
    } else if (res == 0) {
      // Unknown resolution ranks after known within-cap streams.
      points += 10000;
    } else {
      // Exceeds cap: rank closest above cap first as fallback.
      points += (10000 - (res - cap.maxPixels)).clamp(1, 9999);
    }
    return points;
  }

  list.sort((a, b) => score(b).compareTo(score(a)));
  return List<PlaybackEdition>.unmodifiable(list);
}

/// Coarse resolution bucket used by the in-player Sources filter chips.
enum VideoQualityFilter { all, uhd4k, fhd1080, hd720, sd }

bool matchesQualityFilter(PlaybackEdition item, VideoQualityFilter filter) {
  final res = item.resolution ?? 0;
  return switch (filter) {
    VideoQualityFilter.all => true,
    VideoQualityFilter.uhd4k => res >= 1800,
    VideoQualityFilter.fhd1080 => res >= 900 && res < 1800,
    VideoQualityFilter.hd720 => res >= 600 && res < 900,
    VideoQualityFilter.sd => res > 0 && res < 600,
  };
}
