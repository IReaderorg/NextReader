import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'archive.dart';
import 'site.dart';

const _sites = {
  'ireader.novel543.zh': PortSite(
    '4061570483653548699',
    'Novel543',
    'zh',
    1,
    'www.novel543.com',
  ),
  'ireader.quanben.zh': PortSite(
    '4712328156844803272',
    'Quanben',
    'zh',
    1,
    'www.quanben.io',
  ),
  'ireader.shu69.zh': PortSite(
    '3737326052029995756',
    'Shu69',
    'zh',
    1,
    'www.69shu.xyz',
  ),
};

sealed class ChineseSource extends ArchiveSource {
  ChineseSource(
    super.entry,
    super.site, {
    required super.listings,
    required super.search,
    required super.details,
    required super.summary,
    required super.chapters,
    required super.content,
    required super.listImage,
    required super.detailImage,
  });
  static ChineseSource? reviewed(ExtensionListing entry) {
    final site = _sites[entry.packageName];
    if (site == null || !site.matches(entry)) return null;
    return switch (site.name) {
      'Novel543' => _Novel543(entry, site),
      'Quanben' => _Quanben(entry, site),
      'Shu69' => Shu69Source._(entry, site),
      _ => null,
    };
  }

  @override
  void prepareChapter(Document doc) {
    for (final ad in doc.querySelectorAll(
      'ins, [class*=ads], [id*=ads], [class*=google], [id*=google], [class*=recommend], div[align=center], a[href*="javascript:"]',
    )) {
      ad.remove();
    }
  }
}

final class _ByTitleOrId extends CatalogRules {
  const _ByTitleOrId()
    : super(
        '/search/{query}',
        'div.search-list ul.list > li.media, section#detail',
        '.media-content h3 a',
        '.media-content h3 a',
        null,
      );
  @override
  String request(String query, int page) =>
      RegExp(r'^[0-9]{1,30}$').hasMatch(query)
      ? '/$query/'
      : super.request(query, page);
}

final class _Novel543 extends ChineseSource {
  _Novel543(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: CatalogRules(
            '/',
            'ul.list > li.media, ul.list li > a[href^="/"][href\$="/"]',
            '.media-content h3 a',
            '.media-content h3 a',
            null,
          ),
        },
        search: const _ByTitleOrId(),
        details: const DetailRules(
          'section#detail div.media-content.info h1.title',
          author: 'section#detail div.media-content.info p.meta span.author',
        ),
        summary: 'section#detail div.mod div.intro',
        listImage: '.media-left img, img',
        detailImage: 'section#detail div.cover img',
        chapters: const ChapterRules(
          'div.chaplist ul.all li a[href]',
          'self',
          'self',
          false,
        ),
        content: 'div.content.py-5 p',
      );
  @override
  Uri? bookLink(Uri? url) =>
      url != null &&
          !url.hasQuery &&
          RegExp(r'^/[0-9]{1,30}/$').hasMatch(url.path)
      ? url
      : null;

  @override
  (Uri?, String) card(Element item, Uri page, Uri? url, String label) {
    if (item.id == 'detail') {
      return (
        bookLink(page),
        item.querySelector('div.media-content.info h1.title')?.text.trim() ??
            '',
      );
    }
    if (item.localName == 'a') {
      final heading =
          item.querySelector('h3, b, span') ?? item.parent?.querySelector('h3');
      return (bookLink(link(item, page)), heading?.text.trim() ?? '');
    }
    return super.card(item, page, url, label);
  }

  @override
  ChapterSlice first(Document doc, Uri book) {
    final anchor =
        doc.querySelector(
          'div.mod p.action.buttons a.button.is-info[href\$="/dir"]',
        ) ??
        doc.querySelector(
          'div.media-content.info a.button.is-info[href\$="/dir"]',
        );
    final target = link(anchor, book);
    if (target == null || target != book.resolve('dir')) {
      throw const SourceFailure('Invalid Novel543 chapter directory.');
    }
    return (chapters: const [], next: target, total: null);
  }

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final items = <Uri, RemoteChapter>{};
    for (final anchor in doc.querySelectorAll(chapters.items)) {
      final key = link(anchor, base);
      final name = anchor.text.trim();
      if (key == null || name.isEmpty || key == cursor.url || key == book) {
        continue;
      }
      items.putIfAbsent(key, () => (url: key, title: name));
    }
    final reverse =
        doc
            .querySelector(
              'div.chaplist .header button.reverse span:last-child',
            )
            ?.text
            .trim() ==
        '倒序';
    return (
      chapters: (reverse ? items.values.toList().reversed : items.values)
          .toList(),
      next: null,
      total: null,
    );
  }

  @override
  String chapterText(String text) {
    const notices = [
      '請記住本站域名',
      '手機版閱讀網址',
      'novel543',
      '稷下書院',
      '最快更新',
      '最新章節',
      '章節報錯',
      'app',
      'APP',
      '下載',
      '客户端',
      '关注微信',
      '公众号',
      '溫馨提示',
    ];
    return text
        .split('\n\n')
        .where((line) => !notices.any(line.contains))
        .join('\n\n');
  }
}

final class _Quanben extends ChineseSource {
  _Quanben(super.entry, super.site)
    : super(
        listings: const {
          SourceOrder.popular: CatalogRules(
            '/',
            'div.list2, ul.list > li:first-child',
            'h3 > a',
            'h3 > a',
            null,
          ),
        },
        search: const CatalogRules(
          '/index.php?c=book&a=search&keywords={query}',
          'div.list2',
          'h3 > a',
          'h3 > a',
          null,
        ),
        details: const DetailRules('div.list2 h3'),
        summary: 'div.description',
        listImage: 'img',
        detailImage: 'div.list2 img',
        chapters: const ChapterRules(
          'ul.list3 li a[href]',
          'self',
          'self',
          false,
        ),
        content: '#contentbody, #content, .content',
      );

  @override
  Uri? bookLink(Uri? url) {
    if (url == null) return null;
    final root = RegExp(r'^(?:/amp)?(/n/[^/]+/)')
        .firstMatch(url.path)
        ?.group(1);
    return root == null ? null : base.resolve(root);
  }

  @override
  (Uri?, String) card(Element item, Uri page, Uri? url, String label) {
    if (item.localName == 'li') {
      final a = item.querySelector('a');
      final text = a?.text.trim() ?? '';
      return (
        bookLink(link(a, page)),
        text.isEmpty
            ? item.querySelector('span.author')?.text.trim() ?? ''
            : text,
      );
    }
    return super.card(item, page, url, label);
  }

  @override
  String author(Document doc, String fallback) {
    for (final p in doc.querySelectorAll('div.list2 p')) {
      if (p.text.contains('作者:')) {
        return p.querySelector('span')?.text.trim() ?? fallback;
      }
    }
    return fallback;
  }

  @override
  ChapterSlice first(Document doc, Uri book) =>
      (chapters: const [], next: book.resolve('list.html'), total: null);
  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    final items = <Uri, RemoteChapter>{};
    for (final a in doc.querySelectorAll(chapters.items)) {
      final url = link(a, book);
      final name = a.text.trim();
      if (url == null || url.hasQuery || name.isEmpty) {
        continue;
      }
      final file = url.pathSegments.last;
      if (!RegExp(r'^[0-9]{1,9}\.html$').hasMatch(file) ||
          bookLink(url) != book) {
        continue;
      }
      final key = book.resolve(file);
      items.putIfAbsent(key, () => (url: key, title: name));
    }
    int number(RemoteChapter c) =>
        int.parse(c.url.pathSegments.last.split('.').first);
    final sorted = items.values.toList()
      ..sort((a, b) => number(a).compareTo(number(b)));
    return (chapters: sorted, next: null, total: null);
  }

  @override
  String chapterText(String text) => text.replaceAll(RegExp(r'[\t ]+'), ' ');
}

/// The transport checks this private-constructor type before allowing the
/// single public search form. The request cannot use a caller-selected URL.
final class Shu69Source extends ChineseSource {
  Shu69Source._(super.entry, super.site)
    : super(
        listings: {
          for (final rank in const {
            SourceOrder.popular: 'allvisit',
            SourceOrder.weeklyPopular: 'weekvisit',
            SourceOrder.newest: 'postdate',
            SourceOrder.latest: 'lastupdate',
          }.entries)
            rank.key: _books('/rank/${rank.value}/{page}.html'),
        },
        search: _books('/search'),
        details: const AttributeAuthor('h1', 'div.caption-bookinfo > p a'),
        summary: '#bookIntro',
        listImage: 'a.cover > img',
        detailImage: 'div.cover > img',
        chapters: const ChapterRules(
          'dl.panel-chapterlist dd',
          'a',
          'a',
          false,
        ),
        content: '#chaptercontent p',
      );
  static CatalogRules _books(String path) =>
      CatalogRules(path, 'div.book-coverlist', 'h4.name', 'a.cover', null);
  @override
  Uri? bookLink(Uri? url) =>
      url != null && url.path != '/' && url.path != '/search' ? url : null;

  @override
  ChapterSlice first(Document doc, Uri book) {
    final directory = doc.querySelector('dd.all > a');
    if (directory == null) {
      return (
        chapters: _entries(
          doc,
          'div.panel.hidden-xs > dl.panel-chapterlist:nth-child(2) > dd',
        ),
        next: null,
        total: null,
      );
    }
    final target = link(directory, base);
    if (target == null || target == book) {
      throw const SourceFailure('Invalid Shu69 chapter directory.');
    }
    return (chapters: const [], next: target, total: null);
  }

  List<RemoteChapter> _entries(Document doc, String selector) {
    final entries = <Uri, RemoteChapter>{};
    for (final row in doc.querySelectorAll(selector)) {
      final anchor = row.querySelector('a');
      final key = link(anchor, base);
      final title = anchor?.text.trim() ?? '';
      if (key != null && title.isNotEmpty) {
        entries.putIfAbsent(key, () => (url: key, title: title));
      }
    }
    return entries.values.toList();
  }

  @override
  ChapterSlice following(Document doc, Uri book, ArchiveCursor cursor) {
    Uri? next;
    for (final anchor in doc.querySelectorAll('div.listpage a.onclick')) {
      if (!anchor.text.contains('下一页')) continue;
      final raw = anchor.attributes['href'];
      if (raw == null || raw == 'javascript:void(0);') break;
      final url = link(anchor, base);
      if (url == null) {
        throw const SourceFailure('Invalid Shu69 chapter page.');
      }
      if (url != cursor.url) next = url;
      break;
    }
    return (chapters: _entries(doc, chapters.items), next: next, total: null);
  }

  @override
  String chapterText(String text) =>
      text.split('\n\n').where((s) => !s.contains('69书吧')).join('\n\n');
}
