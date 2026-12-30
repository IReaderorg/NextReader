import 'dart:typed_data';

import '../../../sources/domain/saved_media.dart';

typedef LibraryMediaItem = ({
  SavedMedia media,
  Uint8List? artwork,
  double? progress,
  String? positionTitle,
  String? nextTitle,
});

typedef LibraryMediaPage = ({
  List<LibraryMediaItem> items,
  bool hasMore,
  LibraryMediaItem? resume,
});

abstract interface class LibraryMediaQueries {
  /// Local modes include universal, manga, movies, series, audio and history.
  /// History lists one visit per saved work, newest first, without a separate
  /// resume card. Other modes sort by descending SavedMedia.id. Pass the last
  /// visible work ID as the cursor in either order.
  /// The unfiltered 'latest' query (limit 1) returns a media visit only when
  /// it is newer than the most recent library chapter.
  /// Bounded cached thumbnail bytes only. Progress is null or a fraction.
  /// Return the latest resumable item on the first unsearched page only.
  /// Next title is advisory. Open the existing approved source action sheet.
  Future<LibraryMediaPage> queryLibraryMedia({
    required String mode,
    required String search,
    int? before,
    int limit = 24,
  });
}
