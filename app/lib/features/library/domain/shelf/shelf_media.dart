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
  /// Local only. Modes: universal, manga, movies, series (incl. anime), audio.
  /// Filter before paging, descending SavedMedia.id, use the last id as before.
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
