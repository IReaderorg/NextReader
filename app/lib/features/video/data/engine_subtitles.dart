import 'dart:math';
import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../shared/data/bounded_bytes.dart';
import '../../sources/domain/source_attachments.dart' show AttachmentRequest;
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
      transcript: decodeCues(data.transcript),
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
    return decodeCues(await api.videoEmbeddedSubtitles(chunks: chunks));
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
    return decodeCues(await api.videoLocalSubtitles(bytes: bytes));
  }

  @override
  Future<List<SubtitleCue>> source(String ticket, int index) async {
    await ensureEngine();
    return decodeCues(
      await api.videoSourceSubtitles(ticket: ticket, index: index),
    );
  }

  static final _session = Random.secure().nextInt(0x7fffffff);
  static int _sequence = 0;

  AttachmentRequest<T> _request<T>(
    String ticket,
    Future<T> Function(String operation) action,
  ) {
    final id = 'caption.$_session.${++_sequence}';
    var cancelled = false;
    var active = false;
    Future<T> run() async {
      await ensureEngine();
      if (cancelled) throw StateError('video.stale');
      active = true;
      try {
        final value = await action(id);
        if (cancelled) throw StateError('video.stale');
        return value;
      } finally {
        active = false;
      }
    }

    Future<void> cancel() async {
      if (cancelled) return;
      cancelled = true;
      if (!active) return;
      try {
        await api.videoCancelCaption(ticket: ticket, operationId: id);
      } catch (_) {
        // The player also revokes outstanding lookups when it closes.
      }
    }

    return (result: run(), cancel: cancel);
  }

  @override
  AttachmentRequest<SubtitleOptions> alternatives(String ticket) =>
      _request(ticket, (id) async {
        final page = await api.videoCaptionTracks(
          ticket: ticket,
          operationId: id,
        );
        return _options(page);
      });

  @override
  AttachmentRequest<SubtitleOptions> discover(
    String ticket,
    SubtitleOption provider, {
    required bool Function() approved,
  }) => _request(ticket, (id) async {
    if (!provider.provider || !approved()) throw StateError('video.permission');
    final page = await api.videoDiscoverCaptions(
      ticket: ticket,
      operationId: id,
      providerId: provider.id,
      approvedOrigins: provider.origins,
      consent: true,
    );
    if (!approved()) throw StateError('video.stale');
    return _options(page);
  });

  static SubtitleOptions _options(wire.AttachmentCatalog page) => (
    truncated: page.truncated,
    tracks: List<SubtitleOption>.unmodifiable([
      for (final item in page.items)
        (
          provider: item.kind == 'subtitle_provider',
          id: item.id,
          title: item.title,
          language: item.language,
          extractor: item.extractor,
          origins: List<String>.unmodifiable(item.origins),
        ),
    ]),
  );
  @override
  AttachmentRequest<List<SubtitleCue>> loadAlternative(
    String ticket,
    SubtitleOption choice, {
    required bool Function() approved,
  }) => _request(ticket, (id) async {
    if (!approved()) throw StateError('video.permission');
    final rows = await api.videoReadCaption(
      ticket: ticket,
      operationId: id,
      trackId: choice.id,
      approvedOrigins: choice.origins,
      consent: true,
    );
    if (!approved()) throw StateError('video.stale');
    return decodeCues(rows);
  });

  static List<SubtitleCue> decodeCues(List<wire.VideoCue> rows) => [
    for (final row in rows)
      (startMs: row.startMs, endMs: row.endMs, text: row.text),
  ];
}
