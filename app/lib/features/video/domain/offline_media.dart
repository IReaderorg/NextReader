import '../../sources/domain/source_video.dart';

enum FileState { downloading, paused, ready, failed }

enum FileIssue { permission, expired, changed, unsupported, limit, network, busy, storage }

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
});

abstract interface class MediaDownloads {
  Future<List<MediaFile>> list();
  Future<MediaFile?> matching(PlaybackLease current);
  Future<MediaFile> save({
    required PlaybackLease current,
    required String title,
    required String? resumeId,
    required bool Function() approved,
  });
  Future<void> pause(String id);
  Future<void> remove(String id);
  Future<void> suspend();
  Future<PlaybackLease> play(String id);
}
