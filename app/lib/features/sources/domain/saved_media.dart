import 'dart:typed_data';

import 'source.dart';

/// A visit is independent of Library membership. Only a current, approved
/// installation can exchange its local snapshot for a public catalog route.
typedef MediaVisit = ({
  String token,
  String sourceId,
  String title,
  String kind,
  String? positionTitle,
  double? progress,
  Uint8List? artwork,
});

typedef MediaVisitPage = ({List<MediaVisit> items, bool hasMore});
typedef MediaVisitTarget = ({
  Uri book,
  Uri? chapter,
  int? episodeIndex,
  bool video,
  int? savedId,
});

abstract interface class MediaHistoryStore {
  Future<MediaVisitPage> mediaVisits({
    required String search,
    required int limit,
    String? before,
    bool latest = false,
  });
  Future<MediaVisitTarget> mediaVisitTarget(
    Source source,
    MediaVisit visit, {
    required bool Function() current,
    List<String> episodeKeys = const [],
  });
  Future<void> removeMediaVisit(
    MediaVisit visit, {
    required bool Function() approved,
  });
}

/// Only a public work locator is saved. Reading, playback and imports retain
/// their own current permission checks and session lifetimes.
typedef SavedMedia = ({
  int id,
  String sourceId,
  Uri url,
  String title,
  String kind,
  bool hasPosition,
  int positionRevision,
});

typedef SavedMediaReview = ({
  String token,
  String title,
  String kind,
  int? savedId,
});
typedef SavedMediaPage = ({List<SavedMedia> items, bool hasMore});

/// Optional capability for attaching a thumbnail already present in the
/// current session. The image locator is transient and must never be fetched
/// or persisted by this operation.
abstract interface class SavedMediaArtwork {
  Future<void> cacheSavedMediaArtwork(
    Source source,
    SavedMedia row,
    Uri image, {
    required bool Function() approved,
  });
}

abstract interface class SavedMediaStore {
  Future<SavedMediaReview?> reviewMedia(Source source, Uri book);
  Future<SavedMedia> saveMedia(
    Source source,
    Uri book,
    SavedMediaReview review, {
    required bool Function() approved,
  });
  Future<SavedMediaPage> savedMedia({required String query, int? before});
  Future<void> removeMedia(
    SavedMedia item, {
    required bool Function() approved,
  });
}
