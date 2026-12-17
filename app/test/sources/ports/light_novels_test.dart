import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.lightnovelsme.en","id":6348192593570527696,"apk":"ireader-en-lightnovelsme-v2.7.apk","name":"LightNovelsMe","code":7,"version":"2.7","description":"","nsfw":false,"lang":"en"}
]''';

String props(Map<String, dynamic> data) =>
    '<script id="__NEXT_DATA__" type="application/json">${jsonEncode({
      'props': {'pageProps': data},
    })}</script>';

void main() {
  final failure = throwsA(isA<SourceFailure>());
  test(
    'LightNovelsMe verifies the novel identity and public chapter response',
    () async {
      final source = decodeSources(catalogIndex).sources.single;
      final urls = <Uri>[], covers = <Uri>[];
      final book = {
        'novel_name': 'Mist',
        'novel_image': '/mist.jpg',
        'novel_slug': '/mist',
        'novel_id': 47,
      };
      final chapter = {
        'chapter_index': 2,
        'chapter_name': 'Clouds',
        'slug': '/chapter/mist/2',
      };
      final rows = <Map<String, Object>>[
        chapter,
        {
          'chapter_index': 4,
          'chapter_name': 'Pay',
          'locked': true,
          'slug': '/chapter/mist/4',
        },
      ];
      final catalog = HtmlCatalog(
        onCover: (s, b, c) => covers.add(c),
        load: (url, {source}) async {
          urls.add(url);
          return switch (url.path) {
            '/api/search' ||
            '/api/novel/hot-novel' ||
            '/api/novel/latest-release-novel' ||
            '/api/novel/completed-novels' => jsonEncode({
              'results': [
                book,
                {...book, 'novel_slug': '//offsite.test'},
              ],
            }),
            '/novel/mist' => props({
              'novelInfo': {...book, 'novel_description': 'Clouds'},
              'authors': [
                {'name': 'Lou'},
              ],
            }),
            '/api/chapters' => jsonEncode({
              'start': 0,
              'total': rows.length,
              'results': rows,
            }),
            '/chapter/mist/2' => props({
              'cachedChapterInfo': {
                ...chapter,
                'content': '<p>Rain</p><p>Snow</p>',
              },
            }),
            _ => fail('Unexpected request $url'),
          };
        },
      );
      final card = (await catalog.browse(source, '', 3)).single;
      expect(urls.last.query, 'index=40&limit=20');
      for (final order in source.orders) {
        await catalog.browseOrdered(source, order, 1);
      }
      expect((await catalog.browse(source, 'Ice & snow', 1)).single, card);
      expect(urls.last.queryParameters, {
        'keyword': 'Ice & snow',
        'index': '0',
        'limit': '200',
      });
      expect(card.url.path, '/novel/mist');
      final data = await catalog.details(source, card);
      expect(urls.last.query, 'id=47&index=0&limit=5000');
      expect(covers.last.path, '/mist.jpg');
      expect(data.book.author, 'Lou');
      expect(data.summary, 'Clouds');
      expect(data.chapters.single.title, 'Clouds');
      expect(
        await catalog.read(source, data.chapters.single),
        'Clouds\n\nRain\n\nSnow',
      );
      rows.add(chapter);
      await expectLater(catalog.details(source, card), failure);
      rows.last = {...chapter, 'slug': '//another.test/1'};
      await expectLater(catalog.details(source, card), failure);
      book['novel_slug'] = '/other';
      await expectLater(catalog.details(source, card), failure);
    },
  );
}
