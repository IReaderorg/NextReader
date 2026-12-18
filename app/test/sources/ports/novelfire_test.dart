import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novelfire.en","id":7165539527173321330,"apk":"ireader-en-novelfire-v2.23.apk","name":"Novelfire","code":23,"version":"2.23","description":"Read novels from Novel Fire","nsfw":false,"lang":"en"}
]''';

void main() {
  test('Novelfire requests bounded, same-book chapter pages and stops when public HTML ends', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final calls = <Uri>[], covers = <Uri>[];
    var total = 101, unavailable = false, repeat = false;
    final catalog = HtmlCatalog(
      worker: Isolate.run,
      onCover: (s, b, i) => covers.add(i),
      load: (url, {source}) async {
        calls.add(url);
        final n = url.queryParameters['page'] == '1' || repeat ? 1 : 101;
        return switch (url.path) {
          '/search-adv' => '<div class="novel-item"><a href="/book/cloud?tracking=skip"><h4 class="novel-title">Clouds</h4></a><div class="novel-cover"><img src="data:image/x" data-lazy-src="/cloud.jpg"></div></div>',
          '/search' => '<div class="novel-list chapters"><div class="novel-item"><a href="/book/cloud">Clouds</a></div></div>',
          '/book/cloud' =>
            """
         <h1 class="novel-title">Rain clouds</h1><div class="cover"><img src="/rain.jpg"></div>
         <div class="author"><div class="property-item"><span>Kay</span></div></div>
         <div class="summary"><div class="content">Storm</div></div>
         <div class="header-stats"><strong><i class="icon-book-open"></i>$total Chapters</strong></div>
       """,
          '/book/cloud/chapters' =>
            unavailable
                ? '<title>Verification required</title>'
                : """
          <ul class="chapter-list">
           <li><a href="/book/cloud/chapter-$n" title="Chapter $n">Read</a></li>
           <li><a href="/book/cloud/chapter-$n">Duplicate</a></li>
           <li><a href="/book/else/chapter-$n">Other</a></li>
           <li><a href="//else.test/book/cloud/chapter-$n">Another site</a></li>
          </ul>
          <div class="pagination">
            <a href="/book/cloud/chapters?page=2">2</a>
            <a href="//other.test/book/cloud/chapters?page=40">Offsite</a>
          </div>
       """,
          '/book/cloud/chapter-1' => '<div id="content"><p>Sail<nf-ad>Noise</nf-ad></p><p class="box-ads">Ad</p><p>Now</p></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final book = (await catalog.browse(site, '', 2)).single;
    expect(calls.last.queryParameters['sort'], 'rank-top');
    expect(calls.last.queryParameters['page'], '2');
    expect(
      (await catalog.browseOrdered(site, SourceOrder.latest, 1)).single,
      book,
    );
    expect(calls.last.queryParameters['sort'], 'date');
    expect((await catalog.browse(site, 'Sea & sky', 3)).single, book);
    expect(calls.last.queryParameters, {'keyword': 'Sea & sky', 'page': '3'});
    final info = await catalog.details(site, book);
    expect(info.book.title, 'Rain clouds');
    expect(info.book.author, 'Kay');
    expect(info.summary, 'Storm');
    expect(info.chapters.map((c) => c.title), ['Chapter 101', 'Chapter 1']);
    expect(calls.last.query, 'page=2');
    expect(covers.map((u) => u.path), [
      '/cloud.jpg',
      '/cloud.jpg',
      '/rain.jpg',
    ]);
    expect(await catalog.read(site, info.chapters.last), 'Sail\n\nNow');
    unavailable = true;
    await expectLater(catalog.details(site, book), failure);
    expect(calls.last.query, 'page=1');
    unavailable = false;
    repeat = true;
    await expectLater(catalog.details(site, book), failure);
    total = 3201;
    await expectLater(catalog.details(site, book), failure);
    expect(calls.last.path, '/book/cloud');
  });
}
