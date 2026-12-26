import '../../sources/domain/source_video.dart';

/// The lease selects the episode. The player never handles a source URL or
/// a storage key and cannot write progress for any other item.
abstract interface class PlaybackHistory {
  Future<PlaybackProgress?> open(
    PlaybackLease lease, {
    required bool Function() allowed,
    void Function()? onSaveFailure,
  });
  Future<void> clear({required bool Function() approved});
}

abstract interface class PlaybackProgress {
  int get resumeMs;
  void sample(int positionMs, int durationMs, bool ended);
  Future<void> drain();
  void cancel();
}
