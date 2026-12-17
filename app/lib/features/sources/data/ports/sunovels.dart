import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.sunovels.ar': PortSite(
    '4644508340445345656',
    'Sunovels',
    'ar',
    5,
    'sunovels.com',
  ),
};

final class _Library extends CatalogRules {
  const _Library(String filter)
    : super(
        '/library?page={page}$filter',
        'li.list-item a[href*="/novel/"]',
        'h4, h3',
        'self',
        null,
      );
  @override
  String request(String query, int page) {
    if (page < 1) {
      throw const SourceFailure('Invalid page.');
    }
    return super.request(query, page - 1);
  }
}

final class Sunovels extends ArchiveSource {
  Sunovels._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _Library(''),
          SourceOrder.completed: _Library('&status=Completed'),
          SourceOrder.newest: _Library('&status=New'),
        },
        search: const CatalogRules(
          '/search?title={query}',
          'li.list-item a[href*="/novel/"]',
          'h4, h3',
          'self',
          null,
        ),
        details: null,
        summary: null,
        listImage: 'img',
        detailImage: 'meta[property="og:image"]',
        chapters: const ChapterRules(
          'ul.chaptersList a[href]',
          'strong.chapter-title',
          'self',
          false,
        ),
        heading: 'h2',
        content: 'div.chapter-content > p:not(.d-none)',
      );
  static Sunovels? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry) ? Sunovels._(entry, site) : null;
  }

  @override
  Uri? bookLink(Uri? url) {
    if (url == null) return null;
    final slug = RegExp(r'^/novel/([^/]+)/?$').firstMatch(url.path)?.group(1);
    return slug == null ? null : base.resolve('/novel/$slug');
  }

  @override
  String title(Document doc, String fallback) {
    final raw =
        doc.querySelector('meta[property="og:title"]')?.attributes['content'] ??
        '';
    final name = raw
        .replaceFirst(RegExp(r'^رواية\s+'), '')
        .replaceFirst(RegExp(r'\s+\d+\s*$'), '')
        .trim();
    return name.isEmpty ? fallback : name;
  }

  @override
  String description(Document doc, String fallback) =>
      doc
          .querySelector('meta[name=description]')
          ?.attributes['content']
          ?.trim() ??
      fallback;
  @override
  String get fallbackContent => 'section.page-in.content-wrap p:not(.d-none)';
  @override
  String chapterText(String text) => text
      .split('\n\n')
      .where(
        (line) =>
            line.length > 5 &&
            !line.toLowerCase().contains('tahtoh') &&
            !line.contains('شمس الروايات') &&
            !line.startsWith('©'),
      )
      .join('\n\n');

  Uri _page(Uri book, int n) =>
      book.replace(query: 'activeTab=chapters&page=$n');
  @override
  ChapterSlice first(Document doc, Uri book) =>
      (chapters: const [], next: _page(book, 0), total: null);
  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    int total = cursor.total ?? 1;
    if (cursor.total == null) {
      for (final a in doc.querySelectorAll(
        'ul.pagination a[aria-label^=Page]',
      )) {
        final number = int.tryParse(a.text.trim());
        if (number != null && number > total) total = number;
      }
    }
    if (total > 32) {
      throw const SourceFailure('The chapter list exceeds the 32-page limit.');
    }
    final entries = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      final url = link(a, base);
      if (url == null || !url.path.startsWith('${book.path}/')) {
        continue;
      }
      var label = a.attributes['title']?.trim() ?? '';
      if (label.isEmpty) {
        label = a.querySelector(chapters.title)?.text.trim() ?? '';
      }
      if (label.isNotEmpty) {
        entries[url] = (url: url, title: label);
      }
    }
    final next = cursor.index < total ? _page(book, cursor.index) : null;
    return (chapters: entries.values.toList(), next: next, total: total);
  }

  @override
  void sortChapters(List<RemoteChapter> entries) {
    final numbers = <Uri, double>{};
    final pattern = RegExp(r'[0-9]+(?:\.[0-9]+)?');
    for (final c in entries) {
      final part = c.url.path.replaceFirst(RegExp(r'/+$'), '').split('/').last;
      final n =
          double.tryParse(part) ??
          double.tryParse(pattern.firstMatch(c.title)?.group(0) ?? '');
      if (n == null || !n.isFinite || n < 0) return;
      numbers[c.url] = n;
    }
    entries.sort((a, b) => numbers[a.url]!.compareTo(numbers[b.url]!));
  }
}
