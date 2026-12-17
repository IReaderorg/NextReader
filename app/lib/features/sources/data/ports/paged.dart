import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'site.dart';

const _sites = {
  'ireader.novebo.tu': PortSite(
    '33619062789468770',
    'Novebo',
    'tu',
    2,
    'novebo.com',
  ),
  'ireader.novelgecesi.tu': PortSite(
    '525740147206608797',
    'NovelGecesi',
    'tu',
    2,
    'www.novelgecesi.com',
  ),
  'ireader.realmnovel.ar': PortSite(
    '9155405429017944360',
    'Realmnovel',
    'ar',
    6,
    'realmnovel.com',
  ),
};

/// Chapter pages are always derived from the validated book. A supplied
/// cursor may advance one step, never change books or choose a new host.
sealed class PagedSource extends OrderedSource {
  PagedSource(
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

  static PagedSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return switch (site.name) {
      'Novebo' => _Novebo(entry, site),
      'NovelGecesi' => _Gecesi(entry, site),
      'Realmnovel' => _Realm(entry, site),
      _ => null,
    };
  }

  Uri? bookLink(Uri? url) {
    if (url == null || url.pathSegments.isEmpty) return null;
    final path = url.path.replaceFirst(RegExp(r'/+$'), '');
    if (path.isEmpty || !accepts(path)) return null;
    return base.resolve(path);
  }

  bool accepts(String path);
  bool get requireNewChapters => false;
  String description(Document doc, String fallback) => fallback;
  String chapterText(String text) => text;
  ChapterSlice page(Document doc, Uri book, int index);
  Uri? _link(Element? node, Uri book) {
    final path = node?.attributes['href']?.trim();
    if (path == null || path.isEmpty || path.startsWith('#')) return null;
    try {
      return sourceUrl(path, base: book, origin: base);
    } on FormatException {
      return null;
    }
  }
}

final class _OffsetList extends AttributeCatalog {
  const _OffsetList(String path)
    : super(path, 'a[title][href*="/book/"]', 'self');
  @override
  String request(String query, int page) {
    if (page < 1) {
      throw const SourceFailure('Invalid page.');
    }
    return url
        .replaceFirst('{page}', '${page - 1}')
        .replaceFirst('{query}', Uri.encodeComponent(query));
  }
}

final class _Novebo extends PagedSource {
  _Novebo(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _OffsetList('/all-books?page={page}'),
        },
        search: const _OffsetList('/search?result={query}&page={page}'),
        details: const DetailRules('h1', author: '.author a'),
        summary: null,
        listImage: 'img',
        detailImage: 'meta[property="og:image"]',
        chapters: const ChapterRules(
          '.book-chapters .chapters',
          '.ct a',
          '.ct a',
          true,
        ),
        content: 'div.chapter > p, .chapter-content > p, .text-content > p',
      );

  @override
  bool accepts(String path) => RegExp(r'^/book/[a-zA-Z0-9_-]+$').hasMatch(path);
  @override
  String description(Document doc, String fallback) =>
      doc
          .querySelector('meta[name=description]')
          ?.attributes['content']
          ?.trim() ??
      fallback;

  @override
  ChapterSlice page(Document doc, Uri book, int index) {
    final items = <Uri, RemoteChapter>{};
    final prefix = '/chapter/${book.pathSegments.last}/';
    final rows = doc.querySelectorAll(chapters.items);
    if (index > 0 && rows.isEmpty) {
      throw const SourceFailure('Missing chapter page.');
    }
    for (final row in rows) {
      if (row.querySelector('.purchasable') != null) {
        continue;
      }
      final link = row.querySelector(chapters.link);
      final url = _link(link, book);
      if (url == null || !url.path.startsWith(prefix) || url.path == prefix) {
        continue;
      }
      final number = row.querySelector('.cc')?.text.trim() ?? '';
      final label = link!.text.trim();
      if (label.isEmpty) {
        continue;
      }
      items[url] = (
        url: url,
        title: number.isEmpty ? label : 'Bölüm $number: $label',
      );
    }
    final cursor = doc.querySelector('.book-chapters a[rel=next]');
    Uri? next;
    if (cursor != null) {
      final destination = _link(cursor, book);
      final expected = '0,${index + 1}';
      if (destination == null ||
          destination.path != book.path ||
          destination.queryParameters['page'] != expected) {
        throw const SourceFailure('Unexpected Novebo chapter cursor.');
      }
      next = book.replace(queryParameters: {'page': expected});
    }
    return (chapters: items.values.toList(), next: next, total: null);
  }
}

final class _Gecesi extends PagedSource {
  _Gecesi(super.entry, super.site)
    : super(
        listings: {
          for (final order in [
            SourceOrder.popular,
            SourceOrder.newest,
            SourceOrder.rating,
          ])
            order: _series('/seriler?sort=${order.name}&page={page}'),
        },
        search: _series('/?q={query}'),
        details: const DetailRules(
          'h1.series-title',
          author: 'span.series-author',
        ),
        summary: '#series-description',
        listImage: 'div.series-image img',
        detailImage: 'div.series-cover img',
        chapters: const ChapterRules('a[href]', '.episode-title', 'self', true),
        content: '#novel-content .content-text',
        heading: 'h1',
      );
  static AttributeCatalog _series(String path) => AttributeCatalog(
    path,
    'div.series-card',
    'div.series-image a',
    titleSelector: 'h3.series-title a',
    attribute: null,
    maxPage: 50,
  );

  @override
  bool accepts(String path) =>
      RegExp(r'^/(?:[a-zA-Z0-9_-]+/)?[a-zA-Z0-9_-]+$').hasMatch(path);
  @override
  String chapterText(String text) => text
      .split(RegExp(r'(?<=[.!?])\s*(?=[A-ZÇĞİÖŞÜ\[])'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .join('\n\n');

  @override
  ChapterSlice page(Document doc, Uri book, int index) {
    final items = <Uri, RemoteChapter>{};
    final prefix = '/${book.pathSegments.last}/';
    final next = doc
        .querySelectorAll('a[href*=chaptersPage]')
        .any(
          (a) =>
              _link(a, book)?.queryParameters['chaptersPage'] == '${index + 1}',
        );
    if (index > 0 || !next) {
      final numbered = RegExp(r'^Bölüm\s+[0-9]+', caseSensitive: false);
      for (final a in doc.querySelectorAll(chapters.items)) {
        final url = _link(a, book);
        if (url == null) {
          continue;
        }
        final path = url.path.replaceFirst(RegExp(r'/+$'), '');
        final root = path.startsWith('${book.path}/')
            ? '${book.path}/'
            : prefix;
        if (!path.startsWith(root)) {
          continue;
        }
        final episode = path.substring(root.length);
        if (episode.isEmpty || episode.contains('/')) {
          continue;
        }
        final label = (a.querySelector(chapters.title)?.text ?? a.text).trim();
        if (label.isEmpty ||
            !numbered.hasMatch(label) && !a.classes.contains('episode-link')) {
          continue;
        }
        final key = base.resolve('${book.path}/$episode');
        items[key] = (url: key, title: label);
      }
    }
    return (
      chapters: items.values.toList(),
      next: next ? book.replace(query: 'chaptersPage=${index + 1}') : null,
      total: null,
    );
  }

  @override
  bool get requireNewChapters => true;
}

final class _Realm extends PagedSource {
  _Realm(super.entry, super.site)
    : super(
        listings: {SourceOrder.latest: _list('/?page={page}', '/')},
        search: _list('/?q={query}&page={page}', '/?q={query}'),
        details: const DetailRules('article.novel-head h1.h1'),
        summary: 'article.novel-head p.desc',
        listImage: '.g3cover img',
        detailImage: 'article.novel-head img.cover',
        chapters: const ChapterRules(
          'a.chapter-row[href]:not(.is-locked)',
          'self',
          'self',
          false,
        ),
        content: '.chapter-content p',
        heading: 'h1.h1',
      );
  static AttributeCatalog _list(String path, String first) => AttributeCatalog(
    path,
    'a.g3card',
    'self',
    first: first,
    titleSelector: '.g3title',
    attribute: null,
  );
  @override
  bool accepts(String path) =>
      RegExp(r'^/novel/[a-zA-Z0-9_-]+$').hasMatch(path);
  @override
  String chapterText(String text) {
    const skip = [
      'اقرأ فقط على',
      'إقرأ فقط على',
      'تابع القراءة',
      'الفصل السابق',
      'الفصل التالي',
    ];
    return text
        .split('\n')
        .where((s) => s.length >= 3 && !skip.any(s.contains))
        .join('\n\n');
  }

  @override
  ChapterSlice page(Document doc, Uri book, int index) {
    final items = <Uri, RemoteChapter>{};
    final prefix = '${book.path}/chapter/';
    for (final row in doc.querySelectorAll(chapters.items)) {
      final url = _link(row, book);
      if (url == null || !url.path.startsWith(prefix)) {
        continue;
      }
      final raw = url.path
          .substring(prefix.length)
          .replaceFirst(RegExp(r'/+$'), '');
      final number = int.tryParse(raw, radix: 10);
      if (number == null || number < 0) {
        continue;
      }
      items[url] = (url: url, title: 'الفصل $number');
    }
    return (chapters: items.values.toList(), next: null, total: null);
  }
}
