import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.novelfire.en': PortSite(
    '7165539527173321330',
    'Novelfire',
    'en',
    23,
    'novelfire.net',
  ),
};
const _listing =
    '/search-adv?ctgcon=and&totalchapter=0&ratcon=min&rating=0&status=-1&sort=';
const _invalid = SourceFailure(
  'Novelfire did not return a public chapter page.',
);

final class Novelfire extends ArchiveSource {
  Novelfire._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: CatalogRules(
            '${_listing}rank-top&page={page}',
            '.novel-item',
            'h4.novel-title',
            'a',
            null,
          ),
          SourceOrder.latest: CatalogRules(
            '${_listing}date&tagcon=and&page={page}',
            '.novel-item',
            'h4.novel-title',
            'a',
            null,
          ),
        },
        search: const CatalogRules(
          '/search?keyword={query}&page={page}',
          '.novel-list.chapters .novel-item',
          'a',
          'a',
          null,
        ),
        details: const DetailRules(
          '.novel-title',
          author: '.author .property-item > span',
        ),
        summary: '.summary .content',
        listImage: '.novel-cover img',
        detailImage: '.cover > img',
        chapters: const AttributeChapters(
          '.chapter-list li a[href]',
          reverse: true,
        ),
        content: '#content p',
      );
  static Novelfire? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry)
        ? Novelfire._(entry, site)
        : null;
  }

  @override
  List<String> get imageFields => const [
    'data-src',
    'data-lazy-src',
    'data-original',
    'src',
  ];

  @override
  Uri? bookLink(Uri? url) {
    if (url == null) return null;
    final path = RegExp(r'^(/book/[^/]+)/?$').firstMatch(url.path)?.group(1);
    return path == null ? null : base.resolve(path);
  }

  Uri _page(Uri book, int n) => base.resolve('${book.path}/chapters?page=$n');
  int _pages(String? count) {
    if (count == null || count.isEmpty) return 1;
    final n = int.tryParse(count);
    if (n == null || n < 0 || n > 3200) {
      throw const SourceFailure('The chapter list exceeds the 32-page limit.');
    }
    return n == 0 ? 1 : (n + 99) ~/ 100;
  }

  @override
  ChapterSlice first(Document doc, Uri book) {
    final text = doc
        .querySelector('.header-stats .icon-book-open')
        ?.parent
        ?.text;
    return (
      chapters: const [],
      next: _page(book, 1),
      total: _pages(text?.replaceAll(RegExp(r'\D'), '')),
    );
  }

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    var total = cursor.total ?? 1;
    final active = doc
        .querySelector('.pagination .active, .pagination [aria-current=page]')
        ?.text
        .trim();
    if (active != null && int.tryParse(active) != cursor.index) {
      throw _invalid;
    }
    final fromInput = _pages(
      doc.querySelector('#gotochapno')?.attributes['max'],
    );
    if (fromInput > total) {
      total = fromInput;
    }
    for (final a in doc.querySelectorAll('.pagination a[href]')) {
      final url = link(a, cursor.url);
      if (url == null || url.path != cursor.url.path) continue;
      final n = int.tryParse(url.queryParameters['page'] ?? '');
      if (n != null && n > total) {
        total = n;
      }
    }
    if (total > 32) {
      throw const SourceFailure('The chapter list exceeds the 32-page limit.');
    }
    final entries = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      final url = link(a, base);
      if (url == null ||
          !url.path.startsWith('${book.path}/chapter-') ||
          a.classes.contains('locked') ||
          a.parent?.classes.contains('locked') == true) {
        continue;
      }
      var title = a.attributes['title']?.trim() ?? '';
      if (title.isEmpty) {
        title = a.text.trim();
      }
      if (title.isNotEmpty) {
        final key = base.resolve(url.path);
        entries.putIfAbsent(key, () => (url: key, title: title));
      }
    }
    if (entries.isEmpty || entries.length > 100) {
      throw _invalid;
    }
    return (
      chapters: entries.values.toList(),
      next: cursor.index < total ? _page(book, cursor.index + 1) : null,
      total: total,
    );
  }

  @override
  void prepareChapter(Document doc) {
    for (final node in doc.querySelectorAll(
      '.box-ads, .box-notification, #content *',
    )) {
      if (node.classes.contains('box-ads') ||
          node.classes.contains('box-notification') ||
          (node.localName?.startsWith('nf') ?? false)) {
        node.remove();
      }
    }
  }
}
