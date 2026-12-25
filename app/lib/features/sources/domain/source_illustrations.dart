import 'dart:typed_data';

import 'source.dart';

typedef IllustratedChapter = ({String key, String title, String? direction});
typedef IllustratedPage = ({String id, int width, int height, String? alt});
typedef IllustratedPlan = ({
  IllustratedChapter chapter,
  List<IllustratedPage> pages,
  List<String> origins,
});

/// Metadata is available locally. Only an explicitly approved page request
/// may use the network, and page IDs remain opaque outside the engine.
abstract interface class IllustratedSource {
  Future<List<IllustratedChapter>> illustratedChapters(Source source, Uri book);
  Future<IllustratedPlan> illustratedPlan(Source source, Uri book, String chapter);
  Future<Uint8List> illustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  });

  /// One page ID identifies this exact plan, including all of its requests.
  Future<void> closeIllustratedPlan(Source source, Uri book, IllustratedPlan plan);
}
