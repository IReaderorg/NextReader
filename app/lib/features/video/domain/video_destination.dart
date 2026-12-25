import '../../sources/domain/source_video.dart';

enum DestinationIssue {
  invalid,
  expired,
  permission,
  unsupported,
  busy,
  network,
  player,
  unavailable,
}

final class DestinationFailure implements Exception {
  const DestinationFailure(this.issue, this.cause);
  final DestinationIssue issue;
  final Object cause;

  @override
  String toString() => 'video.destination.${issue.name}';
}

abstract interface class VideoDestination {
  Future<void> ensureActive();
  Future<void> setPlaying(bool playing);
  Future<void> close();
}

abstract interface class VideoDestinationClient {
  bool get windows;

  /// Omitting the device selects the local media player. Neither path returns
  /// an address, credential or playback capability to a screen.
  Future<VideoDestination> open({
    required PlaybackLease lease,
    required bool audioOnly,
    required int positionMs,
    required bool Function() approved,
    String? deviceUrl,
  });
}
