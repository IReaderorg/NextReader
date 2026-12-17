import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.novelarab.ar': PortSite(
    '3940288497625517554',
    'NovelArab',
    'ar',
    3,
    'novelarab.com',
  ),
};

final class NovelArab extends ArchiveSource {
  NovelArab._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/new/page/{page}',
            '.page-item-detail',
            '.post-title a',
            attribute: null,
          ),
          SourceOrder.popular: AttributeCatalog(
            '/ranking/page/{page}',
            '.page-item-detail',
            '.post-title a',
            attribute: null,
          ),
        },
        search: const AttributeCatalog(
          '/?s={query}&post_type=wp-manga',
          '.c-tabs-item__content',
          'a[href*="/manga/"]',
          attribute: null,
        ),
        details: const DetailRules(
          '.manga-title h2, .post-title h1',
          author: '.manga-author',
        ),
        summary: '.excerpt-content p',
        listImage: '.item-thumb img, .c-tabs-item__content img',
        detailImage: '.summary_image img',
        chapters: const ChapterRules('a[href]', 'self', 'self', false),
        content: '.reading-content p',
      );

  static NovelArab? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? NovelArab._(entry, site)
        : null;
  }

  @override
  List<String> get imageFields => const ['src', 'data-src'];

  @override
  Uri? bookLink(Uri? url) =>
      url != null &&
          !url.hasQuery &&
          RegExp(r'^/manga/[^/]+/?$').hasMatch(url.path)
      ? url
      : null;

  @override
  (Uri?, String) card(Element item, Uri page, Uri? url, String label) {
    if (item.classes.contains('c-tabs-item__content')) {
      for (final a in item.querySelectorAll(search!.link)) {
        if (a.text.trim().isNotEmpty) {
          return (bookLink(link(a, page)), a.text.trim());
        }
      }
    }
    return super.card(item, page, url, label);
  }

  @override
  ChapterSlice first(Document doc, Uri book) {
    final entries = <Uri, RemoteChapter>{};
    final root = book.path.endsWith('/') ? book.path : '${book.path}/';
    for (final a in doc.querySelectorAll(chapters.items)) {
      final title = a.text.trim();
      if (!title.contains('الفصل') &&
          !title.toLowerCase().contains('chapter')) {
        continue;
      }
      final key = link(a, base);
      if (key != null &&
          key.path.startsWith(root) &&
          key.path != root &&
          !a.classes.contains('locked')) {
        entries.putIfAbsent(key, () => (url: key, title: title));
      }
    }
    return (chapters: entries.values.toList(), next: null, total: null);
  }

  @override
  void prepareChapter(Document doc) {
    if (doc.querySelector(
          '.reading-content img.wp-manga-chapter-img, .reading-content img.wp-manga-reading-image',
        ) !=
        null) {
      throw const SourceFailure('This chapter requires an image reader.');
    }
  }
}
