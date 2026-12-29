import 'dart:typed_data';

import '../../sources/domain/source_attachments.dart' show AttachmentRequest;

typedef SubtitleOption = ({
  bool provider,
  String id,
  String title,
  String? language,
  String? extractor,
  List<String> origins,
});

typedef SubtitleOptions = ({List<SubtitleOption> tracks, bool truncated});

typedef SubtitleCue = ({int startMs, int endMs, String text});

typedef PlaybackMarker = ({int startMs, int endMs, String kind});
typedef PlaybackTimeline = ({
  List<PlaybackMarker> markers,
  List<SubtitleCue> transcript,
  int? previewIntervalMs,
});

abstract interface class SubtitleReader {
  Future<PlaybackTimeline> timeline(String ticket);
  Future<Uint8List> storyboardFrame(String ticket, int positionMs);
  Future<List<SubtitleCue>> embedded(List<String> chunks);
  Future<List<SubtitleCue>?> pick();
  Future<List<SubtitleCue>> source(String ticket, int index);
  AttachmentRequest<SubtitleOptions> alternatives(String ticket);
  AttachmentRequest<SubtitleOptions> discover(
    String ticket,
    SubtitleOption provider, {
    required bool Function() approved,
  });
  AttachmentRequest<List<SubtitleCue>> loadAlternative(
    String ticket,
    SubtitleOption choice, {
    required bool Function() approved,
  });
}
