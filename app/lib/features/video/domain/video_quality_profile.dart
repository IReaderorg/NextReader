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
    final count = prev != null && now.difference(prev.at) < _cooldown
        ? prev.count + 1
        : 1;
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

/// Hardware vs software libmpv decoding mode for compatibility on older SoCs.
enum VideoDecoderMode {
  hw('HW'),
  sw('SW');

  const VideoDecoderMode(this.badge);
  final String badge;
}

/// Active rendering/decoding engine for video playback. Users can switch to
/// WebView as an instant fallback if a device hits a native libmpv quirk.
enum VideoPlayerBackend {
  native('Native (mpv)'),
  webView('WebView');

  const VideoPlayerBackend(this.label);
  final String label;

  static VideoPlayerBackend parse(String? raw) => switch (raw) {
    'webView' => VideoPlayerBackend.webView,
    _ => VideoPlayerBackend.native,
  };
}

/// Supported software audio boost levels (percentage) for quiet audio tracks.
const List<int> videoAudioBoostSteps = <int>[100, 125, 150, 175, 200];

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

/// Curated preferred subtitle language presets for automatic track selection
/// and background online subtitle lookup.
typedef SubtitleLanguagePreset = ({
  String code,
  String label,
  List<String> aliases,
});

const List<SubtitleLanguagePreset> preferredSubtitleLanguages = [
  (code: 'en', label: 'English', aliases: ['en', 'eng', 'english']),
  (
    code: 'fa',
    label: 'Persian',
    aliases: ['fa', 'per', 'fas', 'persian', 'farsi', 'فارسی'],
  ),
  (code: 'ar', label: 'Arabic', aliases: ['ar', 'ara', 'arabic', 'العربية']),
  (code: 'es', label: 'Spanish', aliases: ['es', 'spa', 'spanish', 'español']),
  (
    code: 'fr',
    label: 'French',
    aliases: ['fr', 'fre', 'fra', 'french', 'français'],
  ),
  (
    code: 'de',
    label: 'German',
    aliases: ['de', 'ger', 'deu', 'german', 'deutsch'],
  ),
  (code: 'ru', label: 'Russian', aliases: ['ru', 'rus', 'russian', 'русский']),
  (code: 'tr', label: 'Turkish', aliases: ['tr', 'tur', 'turkish', 'türkçe']),
  (code: 'hi', label: 'Hindi', aliases: ['hi', 'hin', 'hindi', 'हिन्दी']),
  (code: 'ja', label: 'Japanese', aliases: ['ja', 'jpn', 'japanese', '日本語']),
  (code: 'ko', label: 'Korean', aliases: ['ko', 'kor', 'korean', '한국어']),
  (
    code: 'zh',
    label: 'Chinese',
    aliases: ['zh', 'chi', 'zho', 'chinese', '中文'],
  ),
  (
    code: 'pt',
    label: 'Portuguese',
    aliases: ['pt', 'por', 'portuguese', 'português'],
  ),
  (code: 'it', label: 'Italian', aliases: ['it', 'ita', 'italian', 'italiano']),
];

String? subtitleLanguageLabel(String? code) {
  final clean = code?.trim().toLowerCase();
  if (clean == null || clean.isEmpty) return null;
  for (final preset in preferredSubtitleLanguages) {
    if (preset.code == clean) return preset.label;
  }
  return clean.toUpperCase();
}

bool _matchesLanguageTokens(String text, List<String> aliases) {
  final lower = text.trim().toLowerCase();
  if (lower.isEmpty) return false;
  final tokens = lower
      .split(RegExp(r'[\s\-_.,·|/()\[\]]+'))
      .where((t) => t.isNotEmpty)
      .toSet();
  for (final alias in aliases) {
    if (tokens.contains(alias) || lower == alias) return true;
  }
  return false;
}

List<String> _aliasesFor(String code) {
  final clean = code.trim().toLowerCase();
  for (final preset in preferredSubtitleLanguages) {
    if (preset.code == clean || preset.aliases.contains(clean)) {
      return preset.aliases;
    }
  }
  return [clean];
}

/// Returns `-1` if [preferredCode] is `'off'`, the first matching track index
/// in [labels] if found, or `null` if [preferredCode] is unset or no track
/// matches (allowing callers to fall back to online subtitle search).
int? matchPreferredSubtitleTrack(List<String> labels, String? preferredCode) {
  final clean = preferredCode?.trim().toLowerCase();
  if (clean == null || clean.isEmpty) return null;
  if (clean == 'off') return -1;
  final aliases = _aliasesFor(clean);
  for (var i = 0; i < labels.length; i++) {
    if (_matchesLanguageTokens(labels[i], aliases)) return i;
  }
  return null;
}

/// True when an online subtitle search result matches [preferredCode].
bool matchesOnlineSubtitleLanguage(
  String language,
  String display,
  String? preferredCode,
) {
  final clean = preferredCode?.trim().toLowerCase();
  if (clean == null || clean.isEmpty || clean == 'off') return false;
  final aliases = _aliasesFor(clean);
  return _matchesLanguageTokens(language, aliases) ||
      _matchesLanguageTokens(display, aliases);
}
