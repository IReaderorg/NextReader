import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.kolnovel.ar': PortSite(
    '1070515268391361388',
    'KolNovel',
    'ar',
    7,
    'kolnovel.com',
  ),
};
const _invalid = SourceFailure('The KolNovel chapter directory changed.');

final class _Cards extends AttributeCatalog {
  const _Cards(String url)
    : super(
        url,
        'article.kol-series-archive__item, article.kol-search__item, article.maindet, .kol-home-update-row, a[href*="/series/"]',
        'h3[itemprop=headline] a, h2[itemprop=headline] a, .mdinfo h2 a, h3 a, .post-title a',
        attribute: null,
      );
}

final class KolNovel extends ArchiveSource {
  KolNovel._(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: _Cards('/series/?order=update&paged={page}'),
          SourceOrder.popular: _Cards('/series/?order=popular&paged={page}'),
        },
        search: const _Cards('/?s={query}&paged={page}'),
        details: const DetailRules(
          'h1.kol-series-dossier__title, h1.kol-series-editorial__title, .post-title h1, h1[itemprop=name], h1',
          author: '.kol-series-dossier__byline a, .kol-series-editorial__byline a, .author a, .summary-content .author',
        ),
        summary: '.kol-series-dossier__prose, .kol-series-editorial__prose, .summary__content, .description-summary',
        listImage: '.kol-series-archive__cover img, .kol-search__cover img, .mdthumb img, img',
        detailImage: '.kol-series-dossier__cover img, .kol-series-editorial__cover img, .summary_image img',
        chapters: const ChapterRules(
          'li.kol-series-chapter[data-kol-chapter-row]',
          '.kol-series-chapter__title-copy',
          'a.kol-series-chapter__link',
          false,
        ),
        content: '#kol_content p',
      );
  static KolNovel? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    return site != null && site.matches(entry) ? KolNovel._(entry, site) : null;
  }

  @override
  List<String> get imageFields => const ['data-src', 'data-lazy-src', 'src'];

  @override
  Uri? bookLink(Uri? url) {
    if (url == null) return null;
    final path = RegExp(r'^(/series/[^/]+)/?$').firstMatch(url.path)?.group(1);
    return path == null ? null : base.resolve('$path/');
  }

  @override
  (Uri?, String) card(Element item, Uri page, Uri? url, String label) {
    if (item.localName == 'a') {
      return (bookLink(link(item, page)), item.text.trim());
    }
    return super.card(item, page, url, label);
  }

  Uri _page(Uri book, int n) => book.replace(
    query:
        'chapter_volume=__kol_all__&chapter_search=&chapter_order=oldest&chapter_page=$n',
  );

  @override
  ChapterSlice first(Document doc, Uri book) =>
      (chapters: _rows(doc), next: _page(book, 1), total: null);

  // The public all-volumes page takes precedence over the shorter inline list.
  @override
  bool replacesInitialLinks(ChapterSlice directory) => directory.total != null;
  @override
  bool requireNewChapters(ChapterSlice directory) =>
      directory.chapters.isNotEmpty;

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final count = doc
        .querySelector('[data-kol-volume-pages]')
        ?.attributes['data-kol-volume-pages'];
    final declared = count == null ? null : int.tryParse(count);
    if (count != null &&
        (declared == null ||
            declared < cursor.index ||
            declared > 32 ||
            cursor.total != null &&
                cursor.total != 0 &&
                cursor.total != declared)) {
      throw _invalid;
    }
    final total = declared ?? cursor.total ?? 0;
    final rows = _rows(doc);
    if (rows.isEmpty && total > 0) {
      throw _invalid;
    }
    final more = total > 0 ? cursor.index < total : rows.length >= 24;
    return (
      chapters: rows,
      next: more ? _page(book, cursor.index + 1) : null,
      total: rows.isEmpty ? null : total,
    );
  }

  List<RemoteChapter> _rows(Document doc) {
    final primary = doc.querySelectorAll(chapters.items);
    final entries = <Uri, RemoteChapter>{};
    for (final row
        in primary.isEmpty ? doc.querySelectorAll('li[data-id]') : primary) {
      if (row.classes.contains('locked') ||
          row.querySelector('.fa-lock') != null) {
        continue;
      }
      final a =
          row.querySelector(chapters.link) ??
          row.querySelector('a[href*="/shaag"], a[href*="/chapter/"]');
      final url = link(a, base);
      if (url == null) continue;
      final number =
          row.querySelector('.kol-series-chapter__number')?.text.trim() ?? '';
      final field =
          row
              .querySelector('[data-kol-chapter-number]')
              ?.attributes['data-kol-chapter-number']
              ?.trim() ??
          '';
      final prefix = number.isNotEmpty
          ? number
          : field.isEmpty
          ? ''
          : 'فصل $field';
      final name = row.querySelector(chapters.title)?.text.trim() ?? '';
      var title = [
        if (prefix.isNotEmpty) prefix,
        if (!const {'', '—', '-', '–', 'ـ'}.contains(name)) name,
      ].join(' - ');
      if (title.isEmpty) {
        title = a?.text.trim() ?? '';
      }
      if (title.isNotEmpty) {
        entries.putIfAbsent(url, () => (title: title, url: url));
      }
    }
    return entries.values.toList();
  }

  @override
  void sortChapters(List<RemoteChapter> entries) {
    final pattern = RegExp(r'\d+(?:\.\d+)?');
    final numbers = {
      for (final item in entries)
        item.url:
            double.tryParse(pattern.firstMatch(item.title)?.group(0) ?? '') ??
            double.infinity,
    };
    final positions = {
      for (int i = 0; i < entries.length; i++) entries[i].url: i,
    };
    entries.sort(
      (a, b) => numbers[a.url] == numbers[b.url]
          ? positions[a.url]!.compareTo(positions[b.url]!)
          : numbers[a.url]!.compareTo(numbers[b.url]!),
    );
  }

  @override
  String get fallbackContent =>
      '.epcontent p, .reading-content p, .text-left p, .chapter-content p, .entry-content p';

  @override
  String chapterText(String text) => text
      .split('\n\n')
      .where(
        (p) =>
            p.length > 1 &&
            !p.startsWith('PDF') &&
            !p.startsWith('اخبار') &&
            !p.contains('ادعم الرواية'),
      )
      .join('\n\n');
}
