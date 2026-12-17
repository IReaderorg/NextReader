import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novebo.tu","id":33619062789468770,"apk":"ireader-tu-novebo-v2.2.apk","name":"Novebo","code":2,"version":"2.2","description":"Novels from Novebo","nsfw":false,"lang":"tu"},
{"pkg":"ireader.novelgecesi.tu","id":525740147206608797,"apk":"ireader-tu-novelgecesi-v2.2.apk","name":"NovelGecesi","code":2,"version":"2.2","description":"Türkçe novel okuma sitesi","nsfw":false,"lang":"tu"},
{"pkg":"ireader.realmnovel.ar","id":9155405429017944360,"apk":"ireader-ar-realmnovel-v2.6.apk","name":"Realmnovel","code":6,"version":"2.6","description":"RealmNovel: روايات عربية مترجمة ومؤلفة","nsfw":false,"lang":"ar"}
]''';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  Source edition(String name) => sources.singleWhere((s) => s.name == name);
  final failure = throwsA(isA<SourceFailure>());
  test('Novebo guards zero-based cursors, preserves free entries and book identity', () async {
    final site = edition('Novebo');
    final requests = <Uri>[];
    var malicious = false;
    String row(int n) =>
        '<div class="chapters"><span class="cc">$n</span><span class="ct"><a href="/chapter/rain/cloud/day-$n">Rain</a></span></div>';
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/book/rain') {
          return uri.hasQuery
              ? '<div class="book-chapters">${row(1)}</div>'
              : '''<meta name="description" content="Water"><h1>Storm</h1><div class="author"><a>Lee</a></div>
          <div class="book-chapters">${row(2)}
            <div class="chapters"><i class="purchasable"></i><span class="ct"><a href="/chapter/rain/paid">Paid</a></span></div>
            <div class="chapters"><span class="ct"><a href="/chapter/other/key">Wrong</a></span></div>
            <a rel="next" href="/book/rain?page=0%2C${malicious ? 8 : 1}">Next</a>
          </div>''';
        }
        if (uri.path.startsWith('/chapter/')) {
          return '<div class="chapter"><p>One.</p></div>';
        }
        return '<a title="Rain" href="/book/rain"><img src="/img.jpg"></a><a title="Ignore" href="/profile/book/no"></a>';
      },
    );

    final book = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.queryParameters, {'page': '0'});
    expect(book.title, 'Rain');
    expect((await catalog.browse(site, 'Üç & iki', 2)).single, book);
    expect(requests.last.queryParameters, {'page': '1', 'result': 'Üç & iki'});
    final info = await catalog.details(site, book);
    expect(info.summary, 'Water');
    expect(info.book.author, 'Lee');
    expect(info.book.title, 'Storm');
    expect(info.chapters.map((c) => c.title), [
      'Bölüm 1: Rain',
      'Bölüm 2: Rain',
    ]);
    expect(requests.last.queryParameters, {'page': '0,1'});
    expect(await catalog.read(site, info.chapters.first), 'One.');
    malicious = true;
    await expectLater(catalog.details(site, book), failure);
    expect(requests, hasLength(6));
  });

  test('NovelGecesi dispatches bound listings and rejects empty or repeated chapter pages', () async {
    final site = edition('NovelGecesi');
    final requests = <Uri>[];
    var mode = 'normal';
    String row(int n) =>
        '<a href="/storm/b-$n?ref=X#details"><em class="episode-title">Bölüm $n</em> today</a>';
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/storm') {
          final page = uri.queryParameters['chaptersPage'];
          if (page == '1') {
            return '<a href="/storm?chaptersPage=2"></a>${row(2)}';
          }
          if (page == '2') {
            return switch (mode) {
              'repeat' => row(2),
              'empty' => '',
              _ =>
                '${row(1)}<a href="/storm/title/no">Bölüm 0</a><a href="/other/b3">Bölüm 3</a><a href="/storm/more">Ignore</a>',
            };
          }
          return '''<h1 class="series-title">Snow</h1><div id="series-description">Winter</div>
        <span class="series-author">Robin</span>${row(3)}
        <a href="/storm?chaptersPage=1">Next</a>''';
        }
        if (uri.path.startsWith('/storm/')) {
          return '<h1>Start</h1><div id="novel-content"><div class="content-text">Blanket. Çocuk!</div></div>';
        }
        return '<div class="series-card"><h3 class="series-title"><a>Snow</a></h3><div class="series-image"><a href="/storm"></a></div></div>';
      },
    );
    final book = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.queryParameters, {'page': '1', 'sort': 'popular'});
    expect(
      (await catalog.browseOrdered(site, SourceOrder.newest, 50)).single,
      book,
    );
    expect(requests.last.queryParameters, {'page': '50', 'sort': 'newest'});
    await expectLater(
      catalog.browseOrdered(site, SourceOrder.rating, 51),
      failure,
    );
    expect((await catalog.browse(site, 'Train & İzmir', 1)).single, book);
    expect(requests.last.queryParameters, {'q': 'Train & İzmir'});
    final info = await catalog.details(site, book);
    expect(info.summary, 'Winter');
    expect(info.book.author, 'Robin');
    expect(info.chapters.map((c) => c.title), ['Bölüm 1', 'Bölüm 2']);
    expect(info.chapters.first.url.toString(), '${site.base.origin}/storm/b-1');
    expect(
      await catalog.read(site, info.chapters.first),
      'Start\n\nBlanket.\n\nÇocuk!',
    );
    for (final invalid in ['empty', 'repeat']) {
      mode = invalid;
      await expectLater(catalog.details(site, book), failure);
    }
  });

  test('Realmnovel retains open Arabic numbers and filters navigation lines', () async {
    final site = edition('Realmnovel');
    final requests = <Uri>[];
    final covers = <Uri>[];
    final catalog = HtmlCatalog(
      onCover: (source, book, image) => covers.add(image),
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/novel/id') {
          return '''<article class="novel-head"><h1 class="h1">Bird</h1><img class="cover" src="/bird.png"><p class="desc">Sky</p></article>
       <a class="chapter-row is-locked" href="/novel/id/chapter/3">3</a>
       <a class="chapter-row" href="/novel/id/chapter/1">New</a>
       <a class="chapter-row" href="/novel/id/chapter/1">Other</a>
       <a class="chapter-row" href="/novel/foreign/chapter/1">Wrong book</a>
       <a class="chapter-row" href="/novel/id/chapter/2">Today</a>''';
        }
        if (uri.path.contains('/chapter/')) {
          return '<h1 class="h1">First</h1><div class="chapter-content"><p>اقرأ فقط على</p><p>هذه قصة.</p><p>الفصل السابق</p></div>';
        }
        return '<a class="g3card" href="/novel/id"><span class="g3title">Bird</span><div class="g3cover"><img src="/thumb.jpg"></div></a>';
      },
    );
    final book = (await catalog.browse(site, '', 1)).single;
    expect(requests.last, site.base);
    expect((await catalog.browse(site, 'العالم', 1)).single, book);
    expect(requests.last.queryParameters, {'q': 'العالم'});
    expect((await catalog.browse(site, 'العالم', 2)).single, book);
    expect(requests.last.queryParameters, {'q': 'العالم', 'page': '2'});
    final info = await catalog.details(site, book);
    expect(info.summary, 'Sky');
    expect(covers.first.path, '/thumb.jpg');
    expect(covers.last.path, '/bird.png');
    expect(info.chapters.map((c) => c.title), ['الفصل 1', 'الفصل 2']);
    expect(await catalog.read(site, info.chapters.first), 'First\n\nهذه قصة.');
  });
}
