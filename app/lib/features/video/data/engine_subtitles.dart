import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../shared/data/bounded_bytes.dart';
import '../domain/subtitles.dart';

/// The picker sends a single bounded subtitle document to the local engine.
/// Video files, URLs and provider credentials never pass through this adapter.
class EngineSubtitles implements SubtitleReader {
  const EngineSubtitles();

  @override
  Future<PlaybackTimeline> timeline(String ticket) async {
    await ensureEngine();
    final data = await api.videoTimeline(ticket: ticket);
    return (
      previewIntervalMs: data.previewIntervalMs,
      transcript: _cues(data.transcript),
      markers: [
        for (final item in data.markers)
          (startMs: item.startMs, endMs: item.endMs, kind: item.kind),
      ],
    );
  }

  @override
  Future<Uint8List> storyboardFrame(String ticket, int positionMs) async {
    await ensureEngine();
    return api.videoStoryboardFrame(ticket: ticket, positionMs: positionMs);
  }

  @override
  Future<List<SubtitleCue>> embedded(List<String> chunks) async {
    await ensureEngine();
    return _cues(await api.videoEmbeddedSubtitles(chunks: chunks));
  }

  @override
  Future<List<SubtitleCue>?> pick() async {
    final stream = await pickSubtitleStream();
    if (stream == null) return null;
    final bytes = await readBoundedBytes(
      stream,
      maxBytes: 2 * 1024 * 1024,
      overflow: const FormatException('video.limit'),
    );
    await ensureEngine();
    return _cues(await api.videoLocalSubtitles(bytes: bytes));
  }

  @override
  Future<List<SubtitleCue>> source(String ticket, int index) async {
    await ensureEngine();
    return _cues(
      await api.videoSourceSubtitles(ticket: ticket, index: index),
    );
  }

  List<SubtitleCue> _cues(List<wire.VideoCue> rows) => [
    for (final row in rows)
      (startMs: row.startMs, endMs: row.endMs, text: row.text),
  ];
}
