import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const pagesIndex = r'''[
{"pkg":"ireader.allnovelfull.en","id":3273374795580060030,"apk":"ireader-en-allnovelfull-v2.4.apk","name":"AllNovelFull","code":4,"version":"2.4","description":"Read AllNovelFull on NOVGO","nsfw":false,"lang":"en"},
{"pkg":"ireader.novelfull.en","id":1811616907726599068,"apk":"ireader-en-novelfull-v2.9.apk","name":"NovelFull","code":9,"version":"2.9","description":"","nsfw":false,"lang":"en"}
]''';
const formIndex = r'''[
{"pkg":"ireader.arnovel.ar","id":3293873882157672578,"apk":"ireader-ar-arnovel-v2.6.apk","name":"ArNovel","code":6,"version":"2.6","description":"","nsfw":false,"lang":"ar"},
{"pkg":"ireader.translatinotaku.en","id":7147657071576330951,"apk":"ireader-en-translatinotaku-v2.1.apk","name":"TranslatinOtaku","code":1,"version":"2.1","description":"English web novels from TranslatinOtaku","nsfw":false,"lang":"en"}
]''';

void main() {
  final pages = decodeSources(pagesIndex).sources;
  final forms = decodeSources(formIndex).sources;
  test('both chapter archive protocols keep their published editions', () {
    expect(pages.map((s) => s.name), ['AllNovelFull', 'NovelFull']);
    expect(forms.map((s) => s.name), ['ArNovel', 'TranslatinOtaku']);
  });
  for (final source in pages) {
    test('${source.name} follows the book URL only and preserves page order', () async {
      final alias = source.name == 'AllNovelFull';
      final requests = <Uri>[];
      final catalog = HtmlCatalog(
        load: (uri, {source}) async {
          requests.add(uri);
          expect(uri.origin, source!.base.origin);
          if (uri.path == '/book/one') {
            return alias
                ? '<div id="chapter-content"><p>Wave</p></div>'
                : '<p>Wave</p>';
          }
          if (uri.path == '/book/') {
            final page = uri.queryParameters['page'] ?? '1';
            final link = page == '1'
                ? '<a href="/book/one" title="One">Open</a>'
                : '<a href="/book/two" title="Two">Open</a>';
            if (alias) {
              final next = page == '1' ? '/book/?page=2' : '/other/?page=3';
              return '<div class="m-desc"><h1 class="tit">Coast</h1></div><div class="right"><a class="a1">Robin</a></div><div class="inner"><p>Rain</p></div><div class="m-newest2"><ul class="ul-list5"><li>$link</li></ul></div><a data-page-action="next" href="$next">Continue</a>';
            }
            return '<div class="info-holder"><h3 class="title">Coast</h3></div><div class="info"><a>Robin</a></div><div class="desc-text"><p>Rain</p></div><ul class="list-chapter"><li>$link</li><li class="last"><a data-page="1">Last</a></li></ul>';
          }
          return alias
              ? '<div class="ul-list1"><div class="li-row"><div class="txt"><h3><a title="Coast" href="/book/">Read</a></h3></div></div></div>'
              : '<div class="archive"><div class="row"><h3 class="truyen-title"><a title="Coast" href="/book/">Read</a></h3></div></div>';
        },
      );
      final book = (await catalog.browse(source, '', 1)).single;
      expect(book.title, 'Coast');
      expect(
        requests.last.path,
        alias ? '/most-popular' : '/latest-release-novel',
      );
      expect(requests.last.hasQuery, !alias);
      expect(
        (await catalog.browseOrdered(source, SourceOrder.latest, 2)).single,
        book,
      );
      expect(requests.last.queryParameters, {'page': '2'});
      expect((await catalog.browse(source, 'Sea & rain', 2)).single, book);
      expect(requests.last.queryParameters, {
        'page': '2',
        'keyword': 'Sea & rain',
      });
      final info = await catalog.details(source, book);
      expect(info.book.author, 'Robin');
      expect(info.summary, 'Rain');
      expect(info.chapters.map((c) => c.title), ['One', 'Two']);
      expect(await catalog.read(source, info.chapters.first), 'Wave');
      expect(requests, hasLength(alias ? 6 : 7));
    });
  }
  test(
    'NovelFull rejects an excessive page count before requesting chapter data',
    () async {
      final source = pages.last;
      var requests = 0;
      final catalog = HtmlCatalog(
        load: (url, {source}) async {
          requests++;
          return '<ul><li class="last"><a data-page="50000">End</a></li></ul>';
        },
      );
      await expectLater(
        catalog.details(source, (
          title: 'Book',
          url: source.base.resolve('/book/'),
          author: '',
        )),
        throwsA(isA<SourceFailure>()),
      );
      expect(requests, 1);
    },
  );
  for (final source in forms) {
    test(
      '${source.name} supports only scoped chapter POSTs and omits locked rows',
      () async {
        final arabic = source.name == 'ArNovel';
        final requests = <http.Request>[];
        final transport = SourceHttp(
          createClient: () => MockClient((req) async {
            requests.add(req);
            final path = req.url.path;
            if (req.method == 'POST') {
              expect(path, '/novel/cloud/ajax/chapters/');
              expect(req.body, isEmpty);
              return http.Response(
                '<ul><li class="wp-manga-chapter locked"><a href="/novel/cloud/locked/">Locked</a></li><li class="wp-manga-chapter"><i class="fa-lock"></i><a href="/novel/cloud/paid/">Paid</a></li><li class="wp-manga-chapter"><a href="/novel/cloud/start/">Start</a></li></ul>',
                200,
              );
            }
            if (path == '/novel/cloud/start/') {
              return http.Response(
                '<div class="reading-content"><div class="text-left"><p>Sea</p></div></div>',
                200,
              );
            }
            if (path == '/novel/cloud/') {
              return http.Response(
                '<div class="post-title"><h1>Cloud</h1></div><div class="author-content"><a title="Dawn">Robin</a></div>',
                200,
              );
            }
            return http.Response(
              '<div class="page-item-detail c-tabs-item__content"><div class="post-title"><a href="/novel/cloud/">Cloud</a></div></div>',
              200,
            );
          }),
        );
        final catalog = HtmlCatalog(
          load: transport.get,
          postChapters: transport.postChapters,
        );
        final book = (await catalog.browse(source, '', 1)).single;
        expect(requests.first.url.path, '/novel/');
        expect(requests.first.url.hasQuery, arabic);
        expect((await catalog.browse(source, 'كان', 2)).single, book);
        expect(requests.last.url.path, '/page/2/');
        expect(requests.last.url.queryParameters, {
          's': 'كان',
          'post_type': 'wp-manga',
        });
        final info = await catalog.details(source, book);
        expect(info.book.author, 'Dawn');
        expect(info.chapters.single.title, 'Start');
        expect(await catalog.read(source, info.chapters.single), 'Sea');
        for (final path in [
          '/wp-admin/options/',
          '/novel/../delete/',
          '/novel/%2Fadmin/',
          '/novel/x/?secret=1',
        ]) {
          await expectLater(
            transport.postChapters(source, path, alternate: false),
            throwsA(isA<SourceFailure>()),
          );
        }
        expect(requests, hasLength(5));
      },
    );
  }
}
