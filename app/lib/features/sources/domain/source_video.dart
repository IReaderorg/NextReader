import 'source.dart';

/// Public display data only. Media addresses stay inside the source host.
typedef PlaybackEdition = ({
  String id,
  ({String token, int page})? lookup,
  String label,
  String host,
  String? server,
  String? language,
  String? edition,
  String? codec,
  String? format,
  int? resolution,
  bool audioOnly,
  bool deferred,
  bool adaptive,
  bool seekable,
  bool live,
  bool replay,
  DateTime? expiresAt,
  bool castAllowed,
  bool downloadAllowed,
  List<String> subtitles,
  Map<int, String> subtitleDownloads,
});

typedef BroadcastProgramme = ({
  String kind,
  String channel,
  DateTime? startsAt,
  DateTime? endsAt,
  DateTime? replayUntil,
  String state,
  bool liveAllowed,
  bool seekAllowed,
});

typedef PlaybackEpisode = ({
  String key,
  String title,
  int? season,
  BroadcastProgramme? broadcast,
  int? episode,
  List<PlaybackEdition> choices,
});

typedef PlaybackCatalogReview = ({
  String token,
  String sourceId,
  List<String> origins,
  bool audioOnly,
});

typedef PlaybackCatalog = ({
  List<PlaybackEpisode> episodes,
  PlaybackCatalogReview? review,
});

/// Offline inspection returns either the episodes or an offer to load them.
/// Approval covers only this provider's catalog. Tracks keep their own review.
abstract interface class PlaybackCatalogSource {
  Future<PlaybackCatalog> videoCatalog(Source source, Uri book);

  Stream<List<PlaybackEpisode>> resolveVideoCatalog(
    Source source,
    Uri book,
    PlaybackCatalogReview review, {
    required Future<bool> Function(String sourceId, List<String> origins)
    approve,
  });
}

enum PlaybackIssue { expired, permission, unsupported, busy, unavailable }

class PlaybackFailure implements Exception {
  const PlaybackFailure(this.issue, this.cause, {this.sourceIssue});
  final PlaybackIssue issue;
  final Object? cause;

  /// A classified provider failure. Never render the original exception.
  final SourceIssue? sourceIssue;

  @override
  String toString() => 'video.${issue.name}';
}

/// A single in-memory decoder lease. Do not persist or log its address.
class PlaybackLease {
  PlaybackLease(
    this.address,
    this._release, {
    this.redirectOrigin,
    this.redirectDecision,
  });

  final String address;
  final Future<void> Function() _release;
  final Future<String?> Function()? redirectOrigin;
  final Future<void> Function(String origin, {required bool approved})?
  redirectDecision;
  bool get canReviewRedirect =>
      !closing && redirectOrigin != null && redirectDecision != null;
  Future<void>? _closing;

  /// Drain the decoder's final checkpoint before the launching page revokes
  /// its ticket. All callers share one close, including route teardown.
  Future<void> Function()? beforeClose;
  bool get closing => _closing != null;
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final finish = beforeClose;
    beforeClose = null;
    try {
      if (finish != null) {
        await finish().timeout(const Duration(milliseconds: 900));
      }
    } catch (_) {
      // A stalled decoder or disk must never prevent revocation.
    } finally {
      await _release();
    }
  }
}

/// Each batch can be displayed immediately. Dropping the subscription prevents
/// subsequent resolution when a user leaves or chooses another episode.
abstract interface class VideoOptionSource {
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String sourceId, List<String> origins)
    approve,
  });
}

abstract interface class VideoSource {
  Future<List<PlaybackEpisode>> videos(Source source, Uri book);

  Future<PlaybackEdition> previewVideo(
    Source source,
    Uri book,
    PlaybackEdition choice, {
    bool refresh = false,
  });

  Future<PlaybackLease> playVideo(
    Source source,
    Uri book,
    PlaybackEdition choice, {
    required bool consent,
  });
}
