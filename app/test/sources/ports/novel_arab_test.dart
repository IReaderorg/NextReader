import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.novelarab.ar","id":3940288497625517554,"apk":"ireader-ar-novelarab-v2.3.apk","name":"NovelArab","code":3,"version":"2.3","description":"Novels from NovelArab","nsfw":false,"lang":"ar"}
]''';

void main() {
  test(
    'NovelArab accepts public text and rejects an image-only chapter',
    () async {
      final site = decodeSources(catalogIndex).sources.single;
      final calls = <Uri>[], covers = <Uri>[];
      final client = HtmlCatalog(
        onCover: (s, b, c) => covers.add(c),
        load: (url, {source}) async {
          calls.add(url);
          return switch (url.path) {
            '/new/page/1' || '/ranking/page/2' => '<div class="page-item-detail"><div class="post-title"><a href="/manga/sea/">بحر</a></div><div class="item-thumb"><img src="/sea.jpg"></div></div>',
            '/' => '<div class="c-tabs-item__content"><a href="/manga/sea/"><img data-src="/pic.jpg"></a><a href="/manga/sea/">بحر</a></div>',
            '/manga/sea/' =>
              """
        <div class="manga-title"><h2>البحر</h2></div>
        <div class="manga-author">رحيم</div><div class="excerpt-content"><p>شمس</p></div>
        <a href="/manga/sea/1/">الفصل 1</a>
        <a href="/manga/sea/2/">Chapter 2</a>
        <a href="/manga/sea/3/">Other</a>
        <a href="/manga/other/1/">Chapter 1</a>
        <a href="//another.test/manga/sea/3/">Chapter 3</a>
       """,
            '/manga/sea/1/' =>
              '<div class="reading-content"><p>أ</p><p>ب</p></div>',
            '/manga/sea/2/' => '<div class="reading-content"><img class="wp-manga-chapter-img" src="/page.jpg"><p>Navigation only</p></div>',
            _ => fail('Unexpected $url'),
          };
        },
      );
      final book = (await client.browse(site, '', 1)).single;
      expect(
        (await client.browseOrdered(site, SourceOrder.popular, 2)).single,
        book,
      );
      expect((await client.browse(site, 'بحر', 1)).single, book);
      expect(calls.last.queryParameters, {'s': 'بحر', 'post_type': 'wp-manga'});
      expect(covers.map((c) => c.path), ['/sea.jpg', '/sea.jpg', '/pic.jpg']);
      final info = await client.details(site, book);
      expect(info.book.title, 'البحر');
      expect(info.book.author, 'رحيم');
      expect(info.summary, 'شمس');
      expect(info.chapters.map((c) => c.title), ['الفصل 1', 'Chapter 2']);
      expect(await client.read(site, info.chapters.first), 'أ\n\nب');
      await expectLater(
        client.read(site, info.chapters.last),
        throwsA(isA<SourceFailure>()),
      );
    },
  );
}
