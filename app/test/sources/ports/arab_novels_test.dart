import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.arabnovels.ar","id":7557029473695664746,"apk":"ireader-ar-arabnovels-v2.2.apk","name":"ArabNovels","code":2,"version":"2.2","description":"منصة الروايات العربية - روايات متروجة ومؤلفة بالعربية (arabnovels.com)","nsfw":false,"lang":"ar"}
]''';

String chunk(String data) =>
    '<script>self.__next_f.push(${jsonEncode([1, data])})</script>';

void main() {
  test('ArabNovels names its complete catalog before Popular', () {
    final site = decodeSources(catalogIndex).sources.single;
    expect(site.orders, [SourceOrder.all, SourceOrder.popular]);
  });
  test('ArabNovels keeps public series links, validates the chapter index and decodes a byte-counted body', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final calls = <Uri>[];
    var corrupt = false, truncate = false, inline = false;
    const raw = '<p>شمس 🌞</p><p>و مطر</p>';
    final client = HtmlCatalog(
      worker: Isolate.run,
      load: (url, {source}) async {
        calls.add(url);
        final bytes = utf8.encode(raw).length + (truncate ? 300 : 0);
        return switch (url.path) {
          '/novels' => '<article class="group"><a href="/novels/sun/"><h3>شمس</h3></a></article><article class="group"><a href="/novels/sea/"><h3>بحر</h3></a></article>',
          '/novels/sun/' => '<h1>الشمس</h1><a href="/u/42">نور</a><meta property="og:description" content="نهار"><a href="/read/sun/1/">Start</a><a href="/read/alien/3/">Other</a><a href="/read/sun/5/">Locked by index</a>',
          '/read/sun/1/' =>
            inline
                ? '<div id="chapter-body"><p>Plain text</p></div>'
                : chunk(
                    'f:{"number":256,"index":[{"number":5,"locked":true},{"number":2.5},{"number":1,"tags":["A]"]}]}',
                  ),
          '/read/sun/2.5/' =>
            chunk(
                  'a:{"id":"chapter-body","dangerouslySetInnerHTML":{"__html":"\$b"}}\n',
                ) +
                chunk(
                  corrupt
                      ? 'window.alert()'
                      : 'b:T${bytes.toRadixString(16)},${raw}Outside',
                ),
          _ => fail('Unexpected request $url'),
        };
      },
    );
    expect((await client.browse(site, '', 1)).length, 2);
    await client.browseOrdered(site, SourceOrder.popular, 1);
    expect(calls.last.query, 'sort=popular');
    final book = (await client.browse(site, 'شمس', 1)).single;
    expect(calls.last.query, isEmpty);
    final detail = await client.details(site, book);
    expect(detail.book.title, 'الشمس');
    expect(detail.book.author, 'نور');
    expect(detail.summary, 'نهار');
    expect(detail.chapters.map((c) => c.title), ['الفصل 1', 'الفصل 2.5']);
    final chapter = detail.chapters.last;
    expect(await client.read(site, chapter), 'شمس 🌞\n\nو مطر');
    truncate = true;
    await expectLater(client.read(site, chapter), failure);
    corrupt = true;
    await expectLater(client.read(site, chapter), failure);
    inline = true;
    final html = await client.details(site, book);
    expect(await client.read(site, html.chapters.first), 'Plain text');
  });
}
