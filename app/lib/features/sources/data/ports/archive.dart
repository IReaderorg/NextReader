import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

typedef ArchiveCursor = ({Uri url, int index, int? total});

/// Domain objects stay immutable. Only the caller doing an individual book
/// request owns a cursor, including when two books are opened in parallel.
abstract base class ArchiveSource extends OrderedSource {
  ArchiveSource(
    ExtensionListing entry,
    PortSite site, {
    required super.listings,
    required super.search,
    required super.details,
    required super.summary,
    required super.chapters,
    required super.content,
    required this.listImage,
    required this.detailImage,
    this.heading,
  }) : super(
         id: site.id,
         name: site.name,
         language: site.language,
         version: site.code,
         base: Uri.https(site.host, '/'),
         edition: entry,
         toc: null,
       );
  final String listImage, detailImage;
  final String? heading;

  Uri? bookLink(Uri? url);
  (Uri?, String) card(Element item, Uri page, Uri? url, String label) =>
      (bookLink(url), label);
  Element? thumbnail(Element item) => item.querySelector(listImage);
  List<String> listingImageFields(Uri page) => imageFields;
  List<String> get imageFields => const ['data-src', 'src', 'content'];
  String author(Document doc, String fallback) => fallback;
  String title(Document doc, String fallback) => fallback;
  String description(Document doc, String fallback) => fallback;
  void prepareChapter(Document doc) {}
  String chapterText(String text) => text;
  String? get fallbackContent => null;

  ChapterSlice? first(Document doc, Uri book) => null;
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) =>
      throw const SourceFailure('Unexpected chapter page.');
  bool replacesInitialLinks(ChapterSlice directory) => false;
  bool get requireNewChapters => true;
  bool get separateDirectory => true;
  void sortChapters(List<RemoteChapter> entries) {}

  Uri? link(Element? node, Uri current) {
    final value = node?.attributes['href']?.trim();
    if (value == null || value.isEmpty || value.startsWith('#')) return null;
    try {
      return sourceUrl(value, base: current, origin: base);
    } on FormatException {
      return null;
    }
  }
}
