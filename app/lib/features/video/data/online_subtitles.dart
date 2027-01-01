import 'dart:convert';

import '../../../platform/subtitle_http.dart';
import '../domain/subtitles.dart';

typedef OnlineSubtitleHit = ({
  String id,
  String display,
  String language,
  String format,
  Uri url,
});

/// Lightweight client for searching and downloading public online subtitles
/// (SRT/WebVTT) matched by title + optional season/episode.
final class OnlineSubtitleClient {
  const OnlineSubtitleClient();

  static const _timeout = Duration(seconds: 10);
  static const _maxBytes = 2 * 1024 * 1024;

  Future<List<OnlineSubtitleHit>> search({
    required String query,
    int? season,
    int? episode,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final params = <String, String>{
      'q': trimmed,
      if (season != null && season > 0) 'season': '$season',
      if (episode != null && episode > 0) 'episode': '$episode',
    };
    final uri = Uri.https('sub.wyzie.ru', '/search', params);
    final body = await fetchPublicText(
      uri,
      headers: const {'Accept': 'application/json'},
      timeout: _timeout,
      maxBytes: _maxBytes,
    );
    if (body == null) return const [];
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];
    final results = <OnlineSubtitleHit>[];
    for (final raw in decoded.take(40)) {
      if (raw is! Map) continue;
      final urlStr = raw['url'] as String?;
      final parsed = urlStr == null ? null : Uri.tryParse(urlStr);
      if (parsed == null ||
          (parsed.scheme != 'https' && parsed.scheme != 'http')) {
        continue;
      }
      final lang = '${raw['language'] ?? ''}'.trim();
      final display = '${raw['display'] ?? lang}'.trim();
      final format = '${raw['format'] ?? 'srt'}'.trim().toLowerCase();
      results.add((
        id: '${raw['id'] ?? urlStr}',
        display: display.isEmpty ? 'Subtitle' : display,
        language: lang,
        format: format,
        url: parsed,
      ));
    }
    return List<OnlineSubtitleHit>.unmodifiable(results);
  }

  Future<List<SubtitleCue>> download(OnlineSubtitleHit hit) async {
    final text = await fetchPublicText(
      hit.url,
      timeout: _timeout,
      maxBytes: _maxBytes,
    );
    if (text == null) return const [];
    return parseSubtitleText(text);
  }
}

/// Parses standard SRT or WebVTT subtitle text into [SubtitleCue] entries.
List<SubtitleCue> parseSubtitleText(String raw) {
  final normalized = raw
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final blocks = normalized.split(RegExp(r'\n\s*\n'));
  final cues = <SubtitleCue>[];
  final ts = RegExp(
    r'(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})',
  );
  int toMs(String? h, String m, String s, String ms) =>
      ((int.tryParse(h ?? '0') ?? 0) * 3600 +
              int.parse(m) * 60 +
              int.parse(s)) *
          1000 +
      int.parse(ms);
  for (final block in blocks) {
    final lines = block
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) continue;
    var timeIndex = -1;
    RegExpMatch? match;
    for (var i = 0; i < lines.length && i < 2; i++) {
      match = ts.firstMatch(lines[i]);
      if (match != null) {
        timeIndex = i;
        break;
      }
    }
    if (timeIndex < 0 || match == null || timeIndex + 1 >= lines.length) {
      continue;
    }
    final start = toMs(
      match.group(1),
      match.group(2)!,
      match.group(3)!,
      match.group(4)!,
    );
    final end = toMs(
      match.group(5),
      match.group(6)!,
      match.group(7)!,
      match.group(8)!,
    );
    if (end <= start) continue;
    final body = lines
        .sublist(timeIndex + 1)
        .join('\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .trim();
    if (body.isEmpty) continue;
    cues.add((startMs: start, endMs: end, text: body));
  }
  return List<SubtitleCue>.unmodifiable(cues);
}
