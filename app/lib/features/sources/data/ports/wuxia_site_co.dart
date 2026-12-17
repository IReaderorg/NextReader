import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.wuxiaworldsiteco.en': PortSite(
    '1109443794350718243',
    'WuxiaWorldSiteco',
    'en',
    9,
    'wuxiaworldsite.co',
  ),
};

final class _By extends AttributeCatalog {
  const _By(this.field) : super('/ajax-story.ajax', '.item', 'a');
  final String field;

  @override
  bool get paginated => true;
}

final class WuxiaSiteCo extends ArchiveSource {
  WuxiaSiteCo._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _By('real_time'),
          SourceOrder.popular: _By('views'),
        },
        search: const AttributeCatalog('/search/{query}', '.item', 'a'),
        details: const DetailRules(
          'h1.heading_read',
          author: '.content-reading p',
        ),
        summary: '.story-introduction-content p',
        listImage: 'img',
        detailImage: '.img-read img',
        chapters: const ChapterRules('a[href]', 'self', 'self', false),
        content: '.content-story p',
      );

  static WuxiaSiteCo? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? WuxiaSiteCo._(entry, site)
        : null;
  }

  Map<String, String> form(CatalogRules listing, int page) {
    if (listing is! _By ||
        !listings.values.contains(listing) ||
        page < 1 ||
        page > 10000) {
      throw const SourceFailure('Invalid public listing.');
    }
    return {
      'count': '6',
      'genres_include': '',
      'keyword': '',
      'limit': '6',
      'order_by': listing.field,
      'order_type': 'DESC',
      'page': '$page',
    };
  }

  @override
  Uri? bookLink(Uri? url) =>
      url == null || url.path == '/' || url.hasQuery ? null : url;

  @override
  ChapterSlice first(Document doc, Uri book) {
    final id =
        doc
            .querySelector('.story-introduction__toggler span')
            ?.attributes['data-id']
            ?.trim() ??
        '';
    if (!validBookId(id)) {
      throw const SourceFailure('Missing public story ID.');
    }
    return (
      chapters: const [],
      next: base.resolve('/get-full-list.ajax?id=$id'),
      total: null,
    );
  }

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final entries = <Uri, RemoteChapter>{};
    for (final row in doc.querySelectorAll(chapters.items)) {
      final title = row.text.trim(), url = link(row, base);
      if (url == null ||
          url == book ||
          title.isEmpty ||
          row.classes.contains('locked')) {
        continue;
      }
      entries.putIfAbsent(url, () => (title: title, url: url));
    }
    return (chapters: entries.values.toList(), next: null, total: null);
  }

  @override
  void prepareChapter(Document doc) {
    doc.querySelector(content)?.remove();
  }
}
