import '../../sources/domain/source_video.dart';
import 'subtitles.dart' show SubtitleCue;

typedef PersonalCaptions = ({
  List<SubtitleCue> cues,
  int delayMs,
  List<String> translated,
  String? target,
});

enum FileState { downloading, paused, ready, failed }

enum FileIssue { permission, expired, changed, unsupported, limit, network, busy, unavailable, storage }

class OfflineMediaError implements Exception {
  const OfflineMediaError(this.issue, this.cause);
  final FileIssue issue;
  final Object cause;
}

typedef MediaFile = ({
  String id,
  String title,
  String quality,
  String format,
  bool audioOnly,
  FileState state,
  int received,
  int total,
  FileIssue? issue,
  String? subtitle,
  bool hasTimeline,
  int resumeMs,
  int durationMs,
});

/// Display-only information. The approved playback lease still identifies
/// the exact file and the engine decides which streams may be saved.
typedef OfflineEpisode = ({String workTitle, int? season, int? episode});
typedef OfflineEdition = ({
  OfflineEpisode episode,
  String? language,
  String? edition,
  String? codec,
  int? resolution,
});
typedef MediaLibrary = ({
  List<MediaFile> files,
  Map<String, OfflineEdition> details,
});

abstract interface class EpisodeDownloads implements MediaDownloads {
  Future<MediaLibrary> library({required bool includePositions});
  Future<MediaFile> saveEpisode({
    required PlaybackLease current,
    required String title,
    required OfflineEpisode episode,
    required bool Function() approved,
  });
}

abstract interface class MediaDownloads {
  Future<List<MediaFile>> list({bool includePositions = false});
  Future<MediaFile?> matching(PlaybackLease current);
  Future<MediaFile> save({
    required PlaybackLease current,
    required String title,
    required String? resumeId,
    required bool Function() approved,
  });
  Future<MediaFile> saveSubtitle({
    required PlaybackLease current,
    required String id,
    required int index,
    required String language,
    required bool Function() approved,
  });
  Future<String?> personalRevision(
    PlaybackLease current, {
    required bool Function() allowed,
  });
  Future<PersonalCaptions> loadPersonal(
    PlaybackLease current,
    String revision, {
    required bool Function() allowed,
  });
  Future<String?> savePersonal(
    PlaybackLease current, {
    required String? revision,
    required PersonalCaptions? captions,
    required bool Function() approved,
  });
  Future<void> pause(String id);
  Future<void> remove(String id);
  Future<void> suspend();
  Future<PlaybackLease> play(String id);
}
