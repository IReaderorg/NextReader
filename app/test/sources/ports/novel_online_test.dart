import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novelonline.en","id":8534783734268209516,"apk":"ireader-en-novelonline-v2.2.apk","name":"NovelOnline","code":2,"version":"2.2","description":"Novel source based on novelsonline.net","nsfw":false,"lang":"en"}
]''';

void main() {
  test('NovelOnline uses the .net catalog contract, filters search locally and keeps book order', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final calls = <Uri>[];
    final catalog = HtmlCatalog(
      postSearch: (s, q) => fail('This edition never sends title forms.'),
      load: (url, {source}) async {
        expect(url.origin, 'https://novelsonline.net');
        calls.add(url);
        return switch (url.path) {
          '/top-novel/2' => '<div class="top-novel-block"><h2><a href="/bell">Bells</a></h2></div>',
          '/sResults.php' => '<ul><li><a href="/bell">Bells</a></li><li><a href="/sea">Sea</a></li></ul>',
          '/bell' =>
            """
           <h1>Blue bells</h1>
           <div class="novel-detail-item"><h6>Author</h6><ul class="novel-detail-body"><li>Lina</li></ul></div>
           <div class="novel-detail-item"><h6>Description</h6><div class="novel-detail-body">Fields</div></div>
           <ul class="chapter-chs"><li><a href="/bell/1">One</a></li><li><a href="/bell/2">Two</a></li></ul>
         """,
          '/bell/1' => '<div id="contentall">Bell<br>rings</div>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    final first = (await catalog.browse(site, '', 2)).single;
    expect(calls.last.query, 'change_type=top_rated');
    expect(
      (await catalog.browseOrdered(site, SourceOrder.views, 2)).single,
      first,
    );
    expect(calls.last.query, 'change_type=view');
    expect((await catalog.browse(site, 'BELL', 1)).single, first);
    expect(calls.last.query, isEmpty);
    final info = await catalog.details(site, first);
    expect(info.book.title, 'Blue bells');
    expect(info.book.author, 'Lina');
    expect(info.summary, 'Fields');
    expect(info.chapters.map((c) => c.title), ['Two', 'One']);
    expect(await catalog.read(site, info.chapters.last), 'Bell\n\nrings');
    await expectLater(
      catalog.browse(site, '', 101),
      throwsA(isA<SourceFailure>()),
    );
  });
}
