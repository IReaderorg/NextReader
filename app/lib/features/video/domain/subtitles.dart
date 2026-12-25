import 'dart:typed_data';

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
}
