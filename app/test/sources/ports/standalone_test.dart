import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const allNovel = r'''[
{"pkg":"ireader.allnovel.en","id":4368737766418014452,"apk":"ireader-en-allnovel-v2.1.apk","name":"AllNovel","code":1,"version":"2.1","description":"Read novels online","nsfw":false,"lang":"en"}
]''';
const wbNovel = r'''[
{"pkg":"ireader.wbnovel.in","id":6480076862656966258,"apk":"ireader-in-wbnovel-v2.2.apk","name":"WbNovel","code":2,"version":"2.2","description":"","nsfw":false,"lang":"in"}
]''';

void main() {
  test('WbNovel reads archive and search fields, preserving the published order', () async {
    final source = decodeSources(wbNovel).sources.single;
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        if (uri.path == '/all-novel/page/2/') {
          expect(uri.queryParameters, {'m_orderby': 'latest'});
          return '<div class="page-item-detail"><div class="item-thumb"><a title="Pines" href="/story"></a></div></div>';
        }
        if (uri.path == '/page/1/') {
          expect(uri.queryParameters, {'s': 'pines', 'post_type': 'wp-manga'});
          return '<div class="c-tabs-item"><div class="row"><a href="/story">Pines</a></div></div>';
        }
        if (uri.path == '/story') {
          return '<h1 class="post-title">Pines</h1><div class="author-content"><a>Drew</a></div><summary__content><p>Forest</p></summary__content><div class="wp-manga-chapter"><a href="/start">Begin</a></div><div class="wp-manga-chapter"><a href="/end">End</a></div>';
        }
        expect(uri.path, '/start');
        return '<h1 class="cha-tit">Begin</h1><div class="reading-content"><p>New day</p></div>';
      },
    );
    final book = (await catalog.browse(source, '', 2)).single;
    expect((await catalog.browse(source, 'pines', 1)).single, book);
    final info = await catalog.details(source, book);
    expect(info.summary, 'Forest');
    expect(info.book.author, 'Drew');
    expect(info.chapters.map((c) => c.title), ['Begin', 'End']);
    expect(await catalog.read(source, info.chapters.first), 'Begin\n\nNew day');
    await expectLater(
      catalog.browse(source, '', 51),
      throwsA(isA<SourceFailure>()),
    );
  });

  test('AllNovel prefers the numbered archive with a static fallback', () async {
    final source = decodeSources(allNovel).sources.single;
    var field = '301';
    var archive =
        '<option value="/part1" title="One">Part</option><a href="/part2">Two</a><a href="//other.org/">External</a>';
    var requests = 0;
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        if (uri.path == '/latest-release-novel' || uri.path == '/search') {
          expect(
            uri.queryParameters,
            uri.path == '/search' ? {'keyword': 'a & b'} : {'page': '3'},
          );
          return '<div class="archive"><div class="row"><h3><a href="/story" title="Example">...</a></h3></div></div>';
        }
        if (uri.path == '/story') {
          return '<input id="id_post" value="$field"><div class="books"><h3 class="title">Example</h3></div><span class="author">Tess</span><div class="desc-text">Dusk</div><div id="list-chapter"><ul><li><a href="/backup" title="old"><span>Inline</span></a></li></ul></div>';
        }
        if (uri.path == '/ajax-chapter-option') {
          requests++;
          expect(uri.queryParameters, {'novelId': '301'});
          return archive;
        }
        expect(uri.path, '/part1');
        return '<h2>One</h2><div id="chr-content">Mist<br>Wind</div>';
      },
    );
    final book = (await catalog.browse(source, '', 3)).single;
    expect((await catalog.browse(source, 'a & b', 1)).single, book);
    final info = await catalog.details(source, book);
    expect(info.book.author, 'Tess');
    expect(info.summary, 'Dusk');
    expect(info.chapters.map((c) => c.title), ['One', 'Two']);
    expect(
      await catalog.read(source, info.chapters.first),
      'One\n\nMist\n\nWind',
    );
    archive = '';
    expect(
      (await catalog.details(source, book)).chapters.single.title,
      'Inline',
    );
    field = '99&amp;redirect=1';
    expect(
      (await catalog.details(source, book)).chapters.single.title,
      'Inline',
    );
    expect(requests, 2);
  });
}
