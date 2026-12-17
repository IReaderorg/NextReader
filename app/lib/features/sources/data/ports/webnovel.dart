import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.webnovel.en': PortSite(
    '2969574715769350777',
    'Webnovel',
    'en',
    2,
    'www.webnovel.com',
  ),
  'ireader.webnovelcom.en': PortSite(
    '1917247548522700447',
    'WebNovelCom',
    'en',
    9,
    'www.webnovel.com',
  ),
};

final class _Search extends AttributeCatalog {
  const _Search(this.modern)
    : super(
        '/search?keywords={query}&pageIndex={page}',
        modern ? '.j_list_container li a.g_thumb' : 'li a.g_thumb',
        'self',
      );
  final bool modern;

  @override
  String request(String query, int page) {
    if (page < 1) {
      throw const SourceFailure('Invalid page.');
    }
    final fanfic = !modern && query.startsWith('fanfic');
    final keywords = (fanfic ? query.substring('fanfic'.length) : query).trim();
    return Uri(
      path: '/search',
      queryParameters: {
        'keywords': keywords,
        if (!modern) 'type': fanfic ? 'fanfic' : 'novel',
        'pageIndex': '$page',
      },
    ).toString();
  }
}

const _modern = '.j_category_wrapper li a.g_thumb';
const _classic = 'div.j_category_wrapper li.fl a.g_thumb';

/// The two Webnovel editions have different listings and details on the same
/// host. Both expose their public chapters through the book's catalog.
final class WebnovelSource extends ArchiveSource {
  WebnovelSource._(super.entry, super.site, this.modern)
    : super(
        listings: modern
            ? const {
                SourceOrder.popular: AttributeCatalog(
                  '/stories/novel?gender=1&bookStatus=0&orderBy=1&pageIndex={page}',
                  _modern,
                  'self',
                ),
                SourceOrder.rating: AttributeCatalog(
                  '/stories/novel?gender=1&bookStatus=0&orderBy=4&pageIndex={page}',
                  _modern,
                  'self',
                ),
                SourceOrder.latest: AttributeCatalog(
                  '/stories/novel?gender=1&bookStatus=0&orderBy=5&pageIndex={page}',
                  _modern,
                  'self',
                ),
              }
            : const {
                SourceOrder.latest: AttributeCatalog(
                  '/stories/novel?pageIndex={page}&orderBy=5',
                  _classic,
                  'self',
                ),
                SourceOrder.popular: AttributeCatalog(
                  '/stories/novel?pageIndex={page}&orderBy=1',
                  _classic,
                  'self',
                ),
              },
        search: _Search(modern),
        details: modern
            ? null
            : const DetailRules('div.g_col h2', author: 'p.ell a.c_primary'),
        summary: modern ? '.j_synopsis > p' : 'div.g_txt_over p.c_000',
        listImage: 'img',
        detailImage: modern ? '.g_thumb > img' : 'i.g_thumb img:first-child',
        chapters: const AttributeChapters('.volume-item li a'),
        content: '.cha-content p, .cha-words p',
        heading: '.cha-tit',
      );
  final bool modern;

  static WebnovelSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? WebnovelSource._(
            entry,
            site,
            entry.packageName == 'ireader.webnovel.en',
          )
        : null;
  }

  @override
  Uri? bookLink(Uri? url) {
    if (url == null) return null;
    final path = RegExp(r'^/book/[^/]+/?$').firstMatch(url.path);
    return path == null
        ? null
        : base.resolve(url.path.replaceFirst(RegExp(r'/$'), ''));
  }

  @override
  List<String> get imageFields => const ['src'];
  @override
  List<String> listingImageFields(Uri page) =>
      page.path == '/search' ? imageFields : const ['data-original'];

  @override
  String title(Document doc, String fallback) {
    if (!modern) return fallback;
    final value =
        doc.querySelector(detailImage)?.attributes['alt']?.trim() ?? '';
    return value.isNotEmpty ? value : fallback;
  }

  @override
  String author(Document doc, String fallback) {
    if (modern) {
      for (final tag in doc.querySelectorAll('.det-info .c_s')) {
        if (tag.text.trim() == 'Author:') {
          return tag.nextElementSibling?.text.trim() ?? fallback;
        }
      }
    }
    return fallback;
  }

  @override
  ChapterSlice first(Document doc, Uri book) => (
    chapters: const [],
    next: base.resolve('${book.path}/catalog'),
    total: null,
  );

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final entries = <Uri, RemoteChapter>{};
    for (final volume in doc.querySelectorAll('.volume-item')) {
      final label = modern
          ? RegExp(r'Volume\s+\d+').firstMatch(volume.text)?.group(0)
          : null;
      for (final row in volume.querySelectorAll('li')) {
        if (row.querySelector('svg') != null ||
            row.classes.contains('locked')) {
          continue;
        }
        final a = row.querySelector('a[href]');
        final url = link(a, book);
        if (url == null ||
            !url.path.startsWith('${book.path}/') ||
            url.pathSegments.length != 3 ||
            url.pathSegments.last.isEmpty ||
            url.path == cursor.url.path) {
          continue;
        }
        var name = a?.attributes['title']?.trim() ?? '';
        if (name.isEmpty) {
          name = a?.text.trim() ?? '';
        }
        if (name.isEmpty) {
          continue;
        }
        final key = base.resolve(url.path);
        entries[key] = (
          url: key,
          title: label == null ? name : '$label: $name',
        );
      }
    }
    return (chapters: entries.values.toList(), next: null, total: null);
  }

  @override
  void prepareChapter(Document doc) {
    for (final node in doc.querySelectorAll('.para-comment')) {
      node.remove();
    }
  }

  @override
  String get fallbackContent => '.cha-words';
}
