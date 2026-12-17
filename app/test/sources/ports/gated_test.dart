import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novelbin.en","id":1876355330276701201,"apk":"ireader-en-novelbin-v2.4.apk","name":"NovelBin","code":4,"version":"2.4","description":"Read novels from NovelBin","nsfw":true,"lang":"en"},
{"pkg":"ireader.readnovelfull.en","id":2528364313208007455,"apk":"ireader-en-readnovelfull-v2.4.apk","name":"ReadNovelFull","code":4,"version":"2.4","description":"Read novels from ReadNovelFull","nsfw":true,"lang":"en"},
{"pkg":"ireader.tsundoku.pt","id":4543668598314739675,"apk":"ireader-pt-tsundoku-v2.1.apk","name":"Tsundoku","code":1,"version":"2.1","description":"Tsundoku Traduções - Portuguese novel translations","nsfw":true,"lang":"pt"},
{"pkg":"ireader.tunovelaligera.es","id":948400227371517555,"apk":"ireader-es-tunovelaligera-v2.1.apk","name":"TuNovelaLigera","code":1,"version":"2.1","description":"Novelas ligeras en español de Tu Novela Ligera","nsfw":true,"lang":"es"}
]''';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  Source edition(String name) => sources.singleWhere((s) => s.name == name);

  test(
    'the opt-in lookup requires the real adult marker and exact metadata',
    () {
      expect(sources, hasLength(4));
      final saved = decodeSources(encodeSources(sources));
      expect(saved.sources.map((s) => s.edition!.adult), everyElement(isTrue));
      expect(saved.sources.map((s) => s.id), sources.map((s) => s.id));
      expect(
        () => decodeSources(catalogIndex.replaceAll('"nsfw":true,', '')),
        throwsA(isA<SourceFailure>()),
      );
      for (final edited in [
        catalogIndex.replaceAll('"nsfw":true', '"nsfw":false'),
        catalogIndex.replaceAll('"name":"', '"name":"Other'),
      ]) {
        expect(decodeSources(edited).sources, isEmpty);
      }
    },
  );

  for (final full in [false, true]) {
    test(
      'numbered archive uses the selected site and validates each chapter (full = $full)',
      () async {
        final site = edition(full ? 'ReadNovelFull' : 'NovelBin');
        final requests = <Uri>[];
        final prefix = full ? '/wind' : '/b/wind';
        final key = full ? '/wind.html' : prefix;
        String chapter(int n) =>
            '<li><a href="$prefix/chapter-$n-weather.html"><span class="nchr-text">Part $n</span> link</a></li>';
        final archive =
            '''<ul id="list-chapter" class="list-chapter">
     ${chapter(12)}${chapter(2)}${chapter(2)}
     <li><a href="/other/chapter-1-other.html">Other</a></li>
     <li><a href="https://example.com$prefix/chapter-1-other.html">External</a></li>
     </ul>''';
        final catalog = HtmlCatalog(
          load: (url, {source}) async {
            requests.add(url);
            if (url.path == key) {
              return '''<h3 class="title">Wind</h3><div data-novel-id="123"></div>
           <div class="desc-text novel-description-block">Sea</div>
           <div class="novel-info"><div class="author"><a>Lin</a></div></div>
           <div itemprop="author"><meta itemprop="name" content="Lin"></div>
           ${full ? '' : archive}''';
            }
            if (url.path == '/ajax/chapter-archive') {
              expect(full, isTrue);
              expect(url.queryParameters, {'novelId': '123'});
              return archive;
            }
            if (url.path.startsWith('$prefix/chapter-')) {
              return '<div id="chr-content"><p>Storm.</p></div>';
            }
            return '<div class="row"><h3 class="novel-title"><a href="$key">Wind</a></h3></div>';
          },
        );
        final found = (await catalog.browse(site, '', 1)).single;
        expect(
          requests.last.path,
          full ? '/novel-list/latest-release-novel' : '/sort/latest',
        );
        expect(
          (await catalog.browseOrdered(site, SourceOrder.popular, 2)).single,
          found,
        );
        expect(requests.last.queryParameters['page'], '2');
        expect((await catalog.browse(site, 'Day & night', 1)).single, found);
        expect(requests.last.queryParameters['keyword'], 'Day & night');
        final detail = await catalog.details(site, found);
        expect(detail.summary, 'Sea');
        expect(detail.book.author, 'Lin');
        expect(detail.chapters.map((c) => c.title), ['Part 2', 'Part 12']);
        expect(await catalog.read(site, detail.chapters.first), 'Storm.');
      },
    );
  }

  test('Tsundoku restricts the listing to novels and keeps the chapter index order', () async {
    final site = edition('Tsundoku');
    final requests = <Uri>[];
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/manga/waves/') {
          return '''<h1 class="entry-title">Waves</h1><div class="tsinfo"><div class="imptdt">Autor: Lee</div></div>
          <div class="entry-content entry-content-single"><div>Sea</div></div>
          <section id="chapterlist"><ul><li><a href="/one"><span class="chapternum">Um</span></a></li>
          <li><a href="/two"><span class="chapternum">Dois</span></a></li></ul></section>''';
        }
        if (uri.path == '/one') {
          return '<div class="headpost"><h1 class="entry-title">Um</h1></div><div id="readerarea"><p>Azul.</p></div>';
        }
        return '<div class="listupd"><div class="bsx"><a href="/manga/waves/"><span class="tt">Waves</span></a></div></div>';
      },
    );
    final found = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.queryParameters['type'], 'novel');
    expect(requests.last.queryParameters['order'], 'latest');
    expect((await catalog.browse(site, 'Sea', 1)).single, found);
    expect(requests.last.queryParameters['title'], 'Sea');
    final detail = await catalog.details(site, found);
    expect(detail.book.author, 'Lee');
    expect(detail.chapters.map((c) => c.title), ['Um', 'Dois']);
    expect(await catalog.read(site, detail.chapters.first), 'Um\n\nAzul.');
  });

  test('TuNovelaLigera follows only consecutive book pages and excludes links back to the book', () async {
    final site = edition('TuNovelaLigera');
    final requests = <Uri>[];
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/novelas/mar/') {
          final n = uri.queryParameters['lcp_page0'];
          if (n != null) {
            return '''<ul id="lcp_instance_0"><li><a href="/mar-$n">Capítulo $n</a></li>
            <li><a href="/novelas/mar/read">Other</a></li></ul>
            ${n == '1' ? '<a class="lcp_nextlink" href="?lcp_page0=2"></a>' : ''}''';
          }
          return '<div class="post-title"><h1>Mar</h1></div><div class="description-summary"><div class="summary__content">Azul</div></div>';
        }
        if (uri.path == '/mar-1') {
          return '<div class="entry-content_wrap"><p>Sal.</p></div>';
        }
        return '<div class="page-item-detail"><h3 class="post-title"><a href="/novelas/mar/">Mar</a></h3></div>';
      },
    );
    final found = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.path, '/novelas/');
    expect((await catalog.browse(site, 'Mar', 1)).single, found);
    expect(requests.last.queryParameters, {
      's': 'Mar',
      'post_type': 'wp-manga',
    });
    final detail = await catalog.details(site, found);
    expect(detail.summary, 'Azul');
    expect(detail.chapters.map((c) => c.title), ['Capítulo 1', 'Capítulo 2']);
    expect(await catalog.read(site, detail.chapters.first), 'Sal.');
  });
}
