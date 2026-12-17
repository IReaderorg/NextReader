import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.webnovel.en","id":2969574715769350777,"apk":"ireader-en-webnovel-v2.2.apk","name":"Webnovel","code":2,"version":"2.2","description":"Webnovel - Popular web novel platform","nsfw":false,"lang":"en"},
{"pkg":"ireader.webnovelcom.en","id":1917247548522700447,"apk":"ireader-en-webnovelcom-v2.9.apk","name":"WebNovelCom","code":9,"version":"2.9","description":"","nsfw":false,"lang":"en"}
]''';

void main() {
  final sites = decodeSources(catalogIndex).sources;
  test(
    'Webnovel entries share one origin and keep distinct rules and stable IDs',
    () {
      expect(sites.map((s) => s.name), ['Webnovel', 'WebNovelCom']);
      expect(sites.map((s) => s.base.origin).toSet(), {
        'https://www.webnovel.com',
      });
      expect(sites.map((s) => s.id).toSet().length, 2);
      expect(
        decodeSources(encodeSources(sites)).sources.map((s) => s.id),
        sites.map((s) => s.id),
      );
      expect(
        decodeSources(catalogIndex.replaceAll('"nsfw":false', '"nsfw":true'))
            .sources,
        isEmpty,
      );
    },
  );
  for (final s in sites) {
    final modern = s.name == 'Webnovel';
    test(
      '${s.name} preserves public routes, metadata, volume order and paragraph boundaries',
      () async {
        final calls = <Uri>[], covers = <Uri>[];
        var locked = false;
        final client = HtmlCatalog(
          worker: Isolate.run,
          onCover: (source, book, image) => covers.add(image),
          load: (url, {source}) async {
            expect(source, s);
            calls.add(url);
            return switch (url.path) {
              '/stories/novel' || '/search' =>
                """
             <div class="j_category_wrapper j_list_container"><ul>
               <li class="fl"><a class="g_thumb" title="A" href="/book/flight_31"><img data-original="/large" src="/small"></a></li>
               <li class="fl"><a class="g_thumb" title="Foreign" href="//another.test/book/32"></a></li>
               <li class="fl"><a class="g_thumb" title="Wrong" href="/account"></a></li>
             </ul></div>""",
              '/book/flight_31' =>
                modern
                    ? """
             <a class="g_thumb"><img alt="Flight" src="//cdn.test/cover"></a>
             <div class="det-info"><i class="c_s">Other</i><span>Y</span><i class="c_s">Author:</i><span>Jules</span></div>
             <div class="j_synopsis"><p>Sky</p></div>
           """
                    : """
             <div class="g_col"><h2>Flight</h2></div>
             <p class="ell"><a class="c_primary">Jules</a></p>
             <div class="g_txt_over"><p class="c_000">Sky</p></div>
           """,
              '/book/flight_31/catalog' =>
                """
             <div class="volume-item">Volume 1<ul>
              <li><a href="/book/flight_31/night_1" title="Night">${locked ? '<svg></svg>' : ''}</a></li>
              <li><a href="/book/flight_31/pay_2" title="Pay"></a><svg></svg></li>
              <li><a href="/account">Account</a></li>
              <li><a href="/book/other_32/night_7">Other story</a></li>
             </ul></div>
             <div class="volume-item">Volume 2<ul>
              <li><a href="/book/flight_31/day_3">${locked ? '<svg></svg>' : ''}Day</a></li>
             </ul></div>
           """,
              '/book/flight_31/night_1' => '<h1 class="cha-tit">Night</h1><div class="cha-content"><p>Dark<i class="para-comment">2</i></p><p>Stars</p></div>',
              '/book/flight_31/day_3' => '<div class="cha-words">Sunrise</div>',
              _ => fail('Unexpected request $url'),
            };
          },
        );
        final first = (await client.browse(s, '', 3)).single;
        expect(first.title, 'A');
        expect(
          calls.single.query,
          modern
              ? 'gender=1&bookStatus=0&orderBy=1&pageIndex=3'
              : 'pageIndex=3&orderBy=5',
        );
        await client.browseOrdered(
          s,
          modern ? SourceOrder.latest : SourceOrder.popular,
          2,
        );
        expect(calls.last.queryParameters['orderBy'], modern ? '5' : '1');
        final second = (await client.browse(
          s,
          modern ? 'Dark & sky' : 'fanficDark & sky',
          4,
        )).single;
        expect(second, first);
        expect(calls.last.queryParameters, {
          'keywords': 'Dark & sky',
          if (!modern) 'type': 'fanfic',
          'pageIndex': '4',
        });
        expect(covers.map((c) => c.path), ['/large', '/large', '/small']);
        final info = await client.details(s, first);
        expect(info.book.title, 'Flight');
        expect(info.book.author, 'Jules');
        expect(info.summary, 'Sky');
        expect(covers.length, 3);
        expect(
          info.chapters.map((c) => c.title),
          modern ? ['Volume 1: Night', 'Volume 2: Day'] : ['Night', 'Day'],
        );
        expect(
          await client.read(s, info.chapters.first),
          'Night\n\nDark\n\nStars',
        );
        expect(await client.read(s, info.chapters.last), 'Sunrise');
        locked = true;
        await expectLater(
          client.details(s, first),
          throwsA(isA<SourceFailure>()),
        );
      },
    );
  }
}
