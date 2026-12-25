typedef SubtitleCue = ({int startMs, int endMs, String text});

typedef PlaybackMarker = ({int startMs, int endMs, String kind});
typedef PlaybackTimeline = ({
  List<PlaybackMarker> markers,
  List<SubtitleCue> transcript,
});

abstract interface class SubtitleReader {
  Future<PlaybackTimeline> timeline(String ticket);
  Future<List<SubtitleCue>> embedded(List<String> chunks);
  Future<List<SubtitleCue>?> pick();
  Future<List<SubtitleCue>> source(String ticket, int index);
}
