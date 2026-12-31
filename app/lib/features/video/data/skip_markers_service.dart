import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../platform/subtitle_http.dart';
import '../domain/subtitles.dart';

/// Parses an AniSkip v2 response JSON body into normalized [PlaybackMarker]s.
List<PlaybackMarker> parseAniSkipMarkers(String rawJson) {
  final decoded = jsonDecode(rawJson);
  if (decoded is! Map || decoded['found'] != true) return const [];
  final results = decoded['results'];
  if (results is! List) return const [];
  final markers = <PlaybackMarker>[];
  for (final item in results) {
    if (item is! Map) continue;
    final skipType = '${item['skipType'] ?? ''}'.trim().toLowerCase();
    final kind = switch (skipType) {
      'op' || 'mixed-op' => 'intro',
      'ed' || 'mixed-ed' => 'outro',
      'recap' => 'recap',
      _ => '',
    };
    if (kind.isEmpty) continue;
    final interval = item['interval'];
    if (interval is! Map) continue;
    final startSec = interval['startTime'];
    final endSec = interval['endTime'];
    if (startSec is! num || endSec is! num) continue;
    final startMs = (startSec * 1000).round();
    final endMs = (endSec * 1000).round();
    if (startMs < 0 || endMs <= startMs + 3000) continue;
    markers.add((startMs: startMs, endMs: endMs, kind: kind));
  }
  markers.sort((a, b) => a.startMs.compareTo(b.startMs));
  return List<PlaybackMarker>.unmodifiable(markers);
}

/// Merges [extra] skip markers onto [base], skipping overlapping duplicates of
/// the same [PlaybackMarker.kind], and returns them sorted by `startMs`.
List<PlaybackMarker> mergePlaybackMarkers(
  List<PlaybackMarker> base,
  List<PlaybackMarker> extra,
) {
  if (extra.isEmpty) return base;
  final merged = <PlaybackMarker>[...base];
  for (final candidate in extra) {
    final overlaps = merged.any(
      (existing) =>
          existing.kind == candidate.kind &&
          existing.startMs < candidate.endMs &&
          candidate.startMs < existing.endMs,
    );
    if (!overlaps) merged.add(candidate);
  }
  merged.sort((a, b) => a.startMs.compareTo(b.startMs));
  return List<PlaybackMarker>.unmodifiable(merged);
}

/// Looks up automatic Intro / Recap / Outro skip markers (via AniSkip) and
/// remembers per-series manual intro skip windows locally across episodes.
final class SkipMarkersService {
  const SkipMarkersService();

  static const _prefsKey = 'omnira.video.series_intro_map';
  static const _timeout = Duration(seconds: 4);
  static const _maxStoredSeries = 120;
  static final Map<String, int?> _malIdCache = <String, int?>{};

  static String _normalizeSeriesKey(String title) => title
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ');

  Future<Map<String, List<int>>> _loadMap() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return <String, List<int>>{};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, List<int>>{};
      final map = <String, List<int>>{};
      for (final entry in decoded.entries) {
        if (entry.key is String &&
            entry.value is List &&
            (entry.value as List).length == 2 &&
            (entry.value as List)[0] is int &&
            (entry.value as List)[1] is int) {
          map[entry.key as String] = [
            (entry.value as List)[0] as int,
            (entry.value as List)[1] as int,
          ];
        }
      }
      return map;
    } catch (_) {
      return <String, List<int>>{};
    }
  }

  Future<void> _saveMap(Map<String, List<int>> map) async {
    try {
      while (map.length > _maxStoredSeries) {
        map.remove(map.keys.first);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(map));
    } catch (_) {}
  }

  Future<PlaybackMarker?> loadSeriesIntro(String workTitle) async {
    final key = _normalizeSeriesKey(workTitle);
    if (key.isEmpty) return null;
    final map = await _loadMap();
    final span = map[key];
    if (span == null || span.length != 2 || span[1] <= span[0] + 3000) {
      return null;
    }
    return (startMs: span[0], endMs: span[1], kind: 'intro');
  }

  Future<void> saveSeriesIntro(
    String workTitle, {
    required int startMs,
    required int endMs,
  }) async {
    final key = _normalizeSeriesKey(workTitle);
    if (key.isEmpty || startMs < 0 || endMs <= startMs + 3000) return;
    final map = await _loadMap();
    map.remove(key);
    map[key] = [startMs, endMs];
    await _saveMap(map);
  }

  Future<void> clearSeriesIntro(String workTitle) async {
    final key = _normalizeSeriesKey(workTitle);
    if (key.isEmpty) return;
    final map = await _loadMap();
    if (map.remove(key) != null) await _saveMap(map);
  }

  Future<int?> _lookupMalId(String title) async {
    final key = _normalizeSeriesKey(title);
    if (key.isEmpty) return null;
    if (_malIdCache.containsKey(key)) return _malIdCache[key];
    try {
      final uri = Uri.https('api.jikan.moe', '/v4/anime', {
        'q': title.trim(),
        'limit': '1',
      });
      final body = await fetchPublicText(
        uri,
        headers: const {'Accept': 'application/json'},
        timeout: _timeout,
        maxBytes: 256 * 1024,
      );
      if (body == null) return null;
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final data = decoded['data'];
      if (data is! List || data.isEmpty || data.first is! Map) {
        _malIdCache[key] = null;
        return null;
      }
      final malId = (data.first as Map)['mal_id'];
      final id = malId is int && malId > 0 ? malId : null;
      _malIdCache[key] = id;
      return id;
    } catch (_) {
      return null;
    }
  }

  /// Combines locally remembered per-series intro skip windows with automatic
  /// AniSkip lookup for episodic series.
  Future<List<PlaybackMarker>> lookupMarkers({
    required String workTitle,
    int? episode,
    bool allowNetwork = true,
  }) async {
    final results = <PlaybackMarker>[];
    final savedIntro = await loadSeriesIntro(workTitle);
    if (savedIntro != null) results.add(savedIntro);
    if (allowNetwork && episode != null && episode > 0) {
      final malId = await _lookupMalId(workTitle);
      if (malId != null) {
        try {
          final uri = Uri.https(
            'api.aniskip.com',
            '/v2/skip-times/$malId/$episode',
            {
              'types': ['op', 'ed', 'recap'],
              'episodeLength': '0',
            },
          );
          final body = await fetchPublicText(
            uri,
            headers: const {'Accept': 'application/json'},
            timeout: _timeout,
            maxBytes: 128 * 1024,
          );
          if (body != null) {
            return mergePlaybackMarkers(results, parseAniSkipMarkers(body));
          }
        } catch (_) {}
      }
    }
    return List<PlaybackMarker>.unmodifiable(results);
  }
}
