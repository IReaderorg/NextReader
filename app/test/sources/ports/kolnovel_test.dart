import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.kolnovel.ar","id":1070515268391361388,"apk":"ireader-ar-kolnovel-v2.7.apk","name":"KolNovel","code":7,"version":"2.7","description":"ملوك الروايات - روايات عربية مترجمة","nsfw":false,"lang":"ar"}
]''';

void main() {
  test('KolNovel keeps series keys canonical and reads the public all-volume directory', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final calls = <Uri>[];
    var total = 2, repeated = false, missing = false;
    final catalog = HtmlCatalog(
      worker: Isolate.run,
      load: (url, {source}) async {
        calls.add(url);
        final page = url.queryParameters['chapter_page'];
        final n = page == '2' && !repeated ? 12 : 2;
        return switch (url.path) {
          '/series/' => '<article class="kol-series-archive__item"><h3><a href="/series/ice?track=1">Ice</a></h3></article>',
          '/' => '<article class="kol-search__item"><h2 itemprop="headline"><a href="/series/ice/">Ice</a></h2></article>',
          '/series/ice/' when page == null =>
            """
          <h1 class="kol-series-dossier__title">Ice</h1>
          <div class="kol-series-dossier__byline"><a>Kim</a></div>
          <div class="kol-series-dossier__prose">Snow and sky</div>
          <ul><li data-id="9"><a href="/chapter/9">Old page</a></li></ul>
        """,
          '/series/ice/' =>
            missing
                ? '<html></html>'
                : """
          <ul data-kol-volume-pages="$total">
            <li class="kol-series-chapter" data-kol-chapter-row="1">
              <a class="kol-series-chapter__link" data-kol-chapter-number="$n" href="/shaag-cloud-$n/">
                 <span class="kol-series-chapter__title-copy">Cloud</span>
              </a>
            </li>
            <li class="kol-series-chapter" data-kol-chapter-row="2">
              <a href="//other.test/chapter/10">Offsite</a>
            </li>
          </ul>
        """,
          '/shaag-cloud-2/' =>
            '<div id="kol_content"><p>Rain</p><p>PDF link</p><p>Snow</p></div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final book = (await catalog.browse(site, '', 2)).single;
    expect(book.url.path, '/series/ice/');
    expect(calls.last.query, 'order=update&paged=2');
    expect(
      (await catalog.browseOrdered(site, SourceOrder.popular, 1)).single,
      book,
    );
    expect(calls.last.query, 'order=popular&paged=1');
    expect((await catalog.browse(site, 'Sea & sky', 2)).single, book);
    expect(calls.last.queryParameters, {'s': 'Sea & sky', 'paged': '2'});
    final info = await catalog.details(site, book);
    expect(info.book.author, 'Kim');
    expect(info.summary, 'Snow and sky');
    expect(calls.last.queryParameters, {
      'chapter_volume': '__kol_all__',
      'chapter_search': '',
      'chapter_order': 'oldest',
      'chapter_page': '2',
    });
    expect(info.chapters.map((c) => c.title), [
      'فصل 2 - Cloud',
      'فصل 12 - Cloud',
    ]);
    expect(await catalog.read(site, info.chapters.first), 'Rain\n\nSnow');
    repeated = true;
    await expectLater(catalog.details(site, book), failure);
    total = 33;
    await expectLater(catalog.details(site, book), failure);
    expect(calls.last.queryParameters['chapter_page'], '1');
    missing = true;
    expect(
      (await catalog.details(site, book)).chapters.single.title,
      'Old page',
    );
  });
}
