import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../../domain/source.dart';
import 'site.dart';
import 'json.dart';

part 'bright_novels.dart';
part 'cursor_pages.dart';
part 'fenrir.dart';
part 'kakuyomu.dart';
part 'light_novels.dart';
part 'mtl_arabic.dart';
part 'galaxy_novels.dart';
part 'novel_time.dart';
part 'sea_novel.dart';
part 'wattpad.dart';
part 'wuxia_click.dart';
part 'wuxiaworld.dart';

const _sites = {
  'ireader.noveltime.ar': PortSite(
    '5671794839356442001',
    'NovelTime',
    'ar',
    3,
    'novltime.com',
  ),
  'ireader.galaxynovels.ar': PortSite(
    '764266148474396018',
    'GalaxyNovels',
    'ar',
    11,
    'galaxynovels.com',
  ),
  'ireader.mtlarabic.ar': PortSite(
    '773701570674721233',
    'MtlArabic',
    'ar',
    3,
    'mtlarabic.com',
  ),
  'ireader.wuxiaworld.en': PortSite(
    '6540843430852844328',
    'Wuxiaworld',
    'en',
    4,
    'www.wuxiaworld.com',
  ),
  'ireader.seanovel.ar': PortSite(
    '7953088418839296694',
    'SeaNovel',
    'ar',
    3,
    'seanovel.org',
  ),
  'ireader.lightnovelsme.en': PortSite(
    '6348192593570527696',
    'LightNovelsMe',
    'en',
    7,
    'lightnovels.me',
  ),
  'ireader.fenrir.en': PortSite(
    '1971001510155696709',
    'Fenrir',
    'en',
    11,
    'fenrirealm.com',
  ),
  'ireader.fenrirrealm.en': PortSite(
    '5570959485715163161',
    'FenrirRealm',
    'en',
    1,
    'fenrirealm.com',
  ),
  'ireader.kakuyomu.jp': PortSite(
    '1867775413125979803',
    'Kakuyomu',
    'jp',
    2,
    'kakuyomu.jp',
  ),
  'ireader.brightnovels.en': PortSite(
    '5063535590230494450',
    'BrightNovels',
    'en',
    1,
    'brightnovels.com',
  ),
  'ireader.wattpad.en': PortSite(
    '4553407678232489809',
    'Wattpad',
    'en',
    1,
    'www.wattpad.com',
  ),
  'ireader.wuxiaclick.en': PortSite(
    '8205328871368913707',
    'WuxiaClick',
    'en',
    2,
    'wuxia.click',
  ),
};

typedef PortRow = Map<String, dynamic>;
typedef PortCards = (List<RemoteBook>, Map<Uri, Uri>);
typedef ParseMarkup = String Function(Document doc, String selector);
typedef PortOutline = ({
  RemoteBook book,
  String summary,
  Uri? cover,
  List<RemoteChapter> chapters,
  List<Uri> pages,
});

const _invalid = SourceFailure('Invalid or restricted public reading page.');
PortRow _map(Object? value) => value is PortRow ? value : throw _invalid;
Iterable<PortRow> _rows(Object? value) =>
    value is List ? value.whereType<PortRow>() : throw _invalid;
String _string(Object? value) => value is String ? value.trim() : '';
String _nested(Object? value, String key) =>
    value is PortRow ? _string(value[key]) : '';
String _fallback(Object? value, String other) =>
    _string(value).isEmpty ? other : _string(value);
bool _slug(String value) => RegExp(r'^[a-zA-Z0-9_-]{1,256}$').hasMatch(value);
bool _unicodeSlug(String value) =>
    value.length <= 256 &&
    RegExp(r'^[\p{L}\p{M}\p{N}_-]+$', unicode: true).hasMatch(value);
PortRow? _nextProps(Document doc) {
  final text = doc.querySelector('script#__NEXT_DATA__')?.text;
  if (text == null) return null;
  return _map(_map(portJson(text)['props'])['pageProps']);
}

/// A fixed JSON route and parser per edition. Page-provided URLs never
/// control pagination or choose the request host.
sealed class StructuredSource extends OrderedSource {
  StructuredSource(
    ExtensionListing entry,
    PortSite site, {
    required super.listings,
    required super.search,
    required super.chapters,
    required super.content,
  }) : super(
         id: entry.id,
         name: entry.name,
         language: entry.language,
         version: site.code,
         base: Uri.https(site.host, '/'),
         edition: entry,
         details: null,
         summary: null,
         toc: null,
       );
  static StructuredSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return switch (site.name) {
      'NovelTime' => _NovelTime(entry, site),
      'GalaxyNovels' => _GalaxyNovels(entry, site),
      'MtlArabic' => _MtlArabic(entry, site),
      'BrightNovels' => _Bright(entry, site),
      'Wattpad' => _Wattpad(entry, site),
      'WuxiaClick' => _Wuxia(entry, site),
      'Wuxiaworld' => _Wuxiaworld(entry, site),
      'Kakuyomu' => _Kakuyomu(entry, site),
      'LightNovelsMe' => _LightNovels(entry, site),
      'SeaNovel' => _SeaNovel(entry, site),
      'Fenrir' || 'FenrirRealm' => _Fenrir(entry, site),
      _ => null,
    };
  }

  bool apiMarker(Uri? target) => false;
  Uri? indexFor(CatalogRules rules) => null;
  bool get usesCursors => false;
  (PortCards, String?) listing(
    String raw,
    String query,
    CatalogRules rules,
    int page,
    String? index,
  ) => (cards(rows(raw, query.isNotEmpty), query), null);

  PortCards cards(Iterable<PortRow> input, String query) {
    final books = <Uri, RemoteBook>{}, covers = <Uri, Uri>{};
    for (final row in input.take(250)) {
      if (unavailableRow(row) || !matches(row, query)) continue;
      final found = book(row);
      if (found == null || found.title.isEmpty) continue;
      books[found.url] = found;
      if (cover(row) case final image?) covers[found.url] = image;
    }
    return (books.values.toList(), covers);
  }

  RemoteBook verified(PortRow row, Uri url) {
    final result = book(row);
    if (result == null ||
        result.title.isEmpty ||
        result.url != url ||
        unavailableRow(row)) {
      throw _invalid;
    }
    return result;
  }

  bool matches(PortRow row, String query) => true;
  Iterable<PortRow> rows(String raw, bool search);
  RemoteBook? book(PortRow row);
  Uri? cover(PortRow row);
  Uri detailsUrl(Uri url);
  PortOutline outline(String raw, Uri bookUrl, ParseMarkup markup);
  bool metadataPage(Uri page) => false;
  ChapterSlice nextChapters(String raw, Uri book, Uri page) =>
      (chapters: additional(raw, book, page), next: null, total: null);
  List<RemoteChapter> additional(String raw, Uri book, Uri page) =>
      throw _invalid;
  void sort(List<RemoteChapter> chapters) {}
  bool isChapter(Uri url);
  Uri chapterUrl(Uri url) => url;
  String readAt(Uri url, String raw, ParseMarkup markup) => read(raw, markup);
  String read(String raw, ParseMarkup markup);
}

base class _Listing extends CatalogRules {
  const _Listing(String url, String items)
    : super(url, items, 'title', 'slug', null);
}
