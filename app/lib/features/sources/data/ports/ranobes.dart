import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'json.dart';
import 'site.dart';

const _sites = {
  'ireader.ranobes.en': PortSite(
    '7992304614005451099',
    'Ranobes',
    'en',
    12,
    'ranobes.top',
  ),
  'ireader.ranobes.ru': PortSite(
    '2142278276308964093',
    'Ranobes',
    'ru',
    3,
    'ranobes.com',
  ),
};
const _search = '/index.php?do=search&subaction=search&search_start=';
const _invalid = SourceFailure('Invalid Ranobes chapter list.');

final class _TitleSearch extends CatalogRules {
  const _TitleSearch()
    : super(
        '$_search{page}&full_search=0&result_from=1&story={query}',
        '.shortstory',
        '.title',
        '.title a[href]',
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

sealed class Ranobes extends ArchiveSource {
  Ranobes(
    super.entry,
    super.site, {
    required super.listings,
    required super.search,
    required super.details,
    required super.summary,
    required super.listImage,
    required super.detailImage,
    required super.chapters,
    required super.content,
  });

  static Ranobes? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return site.language == 'en'
        ? _English(entry, site)
        : _Russian(entry, site);
  }
}

final class _Russian extends Ranobes {
  static const _link = 'a[href*="/ranobe/"]';
  static const _body = '.text, .chapter-content, .entry-content';
  _Russian(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: AttributeCatalog(
            '/ranobe/page/{page}/',
            _link,
            'self',
            first: '/ranobe/',
          ),
        },
        search: const AttributeCatalog(
          '${_search}0&full_search=1&result_from=1&story={query}',
          _link,
          'self',
        ),
        details: const DetailRules(
          'h1, .novel-title',
          author: '.author, .novel-info .author',
        ),
        summary: '.cont-text, .description, .full-text',
        listImage: 'img',
        detailImage:
            '.novel-cover img, .full-text img, meta[property="og:image"]',
        chapters: const ChapterRules(
          'a[href*="/chapters/"]',
          'self',
          'self',
          false,
        ),
        content: '.text p, .chapter-content p, .entry-content p',
      );

  @override
  Uri? bookLink(Uri? url) =>
      url != null &&
          url.path.startsWith('/ranobe/') &&
          url.path.endsWith('.html')
      ? url
      : null;

  @override
  ChapterSlice first(Document doc, Uri book) {
    final entries = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      final key = link(a, base);
      final label = a.text.trim();
      if (key == null ||
          !key.path.startsWith('/chapters/') ||
          !key.path.endsWith('.html') ||
          label.isEmpty ||
          label.contains('Оглавление') ||
          label.contains('Начать чтение')) {
        continue;
      }
      entries.putIfAbsent(key, () => (url: key, title: label));
    }
    return (chapters: entries.values.toList(), next: null, total: null);
  }

  @override
  String get fallbackContent => _body;
}

final class _English extends Ranobes {
  _English(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.latest: CatalogRules(
            '/novels/page/{page}/',
            '.short-cont',
            '.title',
            '.title a[href]',
            null,
          ),
          SourceOrder.popular: CatalogRules(
            '/ranking/cstart={page}&ajax=true',
            '.rank-story',
            '.title',
            '.title a[href]',
            null,
          ),
        },
        search: const _TitleSearch(),
        details: const DetailRules('h1.title', author: '.tag_list a'),
        summary: '.cont-in .showcont-h .moreless__full',
        listImage: '.fit-cover img',
        detailImage: '.r-fullstory-poster a',
        chapters: const AttributeChapters('.cat_line', reverse: true),
        content: '.shortstory h1, .shortstory h3, .shortstory p',
      );
  static final _id = RegExp(r'/([1-9][0-9]{0,18})(?=-|/|\.|$)');
  String? _number(Uri url) => _id.firstMatch(url.path)?.group(1);

  @override
  Uri? bookLink(Uri? url) =>
      url == null || url.hasQuery || _number(url) == null ? null : url;

  @override
  (Uri?, String) card(Element item, Uri page, Uri? url, String label) {
    final anchor =
        item.querySelector('.title a[href]') ?? item.querySelector('a[href]');
    return (
      bookLink(url ?? link(anchor, page)),
      label.isEmpty ? anchor?.text.trim() ?? '' : label,
    );
  }

  @override
  List<String> get imageFields => const ['href'];
  @override
  List<String> listingImageFields(Uri page) => const ['src'];
  @override
  Element? thumbnail(Element item) {
    final img = super.thumbnail(item);
    if (img?.attributes['src']?.isNotEmpty == true) return img;
    final style =
        item.querySelector('figure, .cont-in .cover')?.attributes['style'] ??
        '';
    final path = RegExp(r'''url\(\s*['"]?([^'")]+)''')
        .firstMatch(style)
        ?.group(1);
    return path == null ? null : (Element.tag('img')..attributes['src'] = path);
  }

  @override
  String title(Document doc, String fallback) {
    final text =
        doc
            .querySelector('h1.title')
            ?.nodes
            .whereType<Text>()
            .map((n) => n.data)
            .join()
            .trim() ??
        '';
    return text.isEmpty ? fallback : text;
  }

  Uri _page(Uri book, int n) =>
      base.resolve('/chapters/${_number(book)}/page/$n/');
  @override
  ChapterSlice first(Document doc, Uri book) =>
      (chapters: const [], next: _page(book, 1), total: null);

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final assignment = RegExp(r'window\.__DATA__\s*=\s*');
    final entries = <Uri, RemoteChapter>{};
    for (final script in doc.querySelectorAll('script')) {
      final text = script.text;
      final match = assignment.firstMatch(text);
      if (match == null) continue;
      final data = portJson(
        text.substring(match.end).trim().replaceFirst(RegExp(r';$'), ''),
      );
      final total = data['pages_count'] ?? 1;
      final rows = data['chapters'];
      if (total is! int ||
          total < cursor.index ||
          total > 32 ||
          rows is! List ||
          cursor.total != null && total != cursor.total ||
          data['book_id'] != null &&
              data['book_id'].toString() != _number(book)) {
        throw _invalid;
      }
      for (final row in rows) {
        if (row is! Map) {
          throw _invalid;
        }
        final n = row['id'].toString();
        final title = row['title'];
        if (!validBookId(n) || title is! String || title.trim().isEmpty) {
          throw _invalid;
        }
        final uri = base.resolve('/read-$n.html');
        entries[uri] = (url: uri, title: title.trim());
      }
      return (
        chapters: entries.values.toList(),
        next: cursor.index < total ? _page(book, cursor.index + 1) : null,
        total: total,
      );
    }
    final primary = doc.querySelectorAll(chapters.items);
    for (final item
        in primary.isEmpty
            ? doc.querySelectorAll('#dle-content a[href]')
            : primary) {
      final a = primary.isEmpty ? item : item.querySelector('a[href]');
      final heading = item.querySelector('h6');
      if (primary.isEmpty && heading == null) {
        continue;
      }
      final key = link(a, base);
      if (key == null || !key.path.endsWith('.html')) continue;
      var title = a?.attributes['title']?.trim() ?? '';
      if (title.isEmpty) {
        title = heading?.text.trim() ?? a?.text.trim() ?? '';
      }
      if (title.isNotEmpty) {
        entries[key] = (url: key, title: title);
      }
    }
    final total = cursor.total ?? 1;
    return (
      chapters: entries.values.toList(),
      next: cursor.index < total ? _page(book, cursor.index + 1) : null,
      total: total,
    );
  }

  @override
  void prepareChapter(Document doc) {
    final body =
        doc.querySelector('.shortstory') ?? doc.querySelector('#dle-content');
    if (body == null ||
        !body.querySelectorAll('p').any((p) => p.text.trim().isNotEmpty)) {
      throw _invalid;
    }
  }

  @override
  String get fallbackContent =>
      '#dle-content h1, #dle-content h3, #dle-content p';
}
