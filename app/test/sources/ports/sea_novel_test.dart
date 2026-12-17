import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.seanovel.ar","id":7953088418839296694,"apk":"ireader-ar-seanovel-v2.3.apk","name":"SeaNovel","code":3,"version":"2.3","description":"روايات عربية مترجمة - بحر الروايات","nsfw":false,"lang":"ar"}
]''';

void main() {
  test('SeaNovel finds both titles locally and requests only the next public chapter offset', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final calls = <Uri>[], covers = <Uri>[];
    var repeated = false, partial = false;
    final card = {
      'slug': 'rain',
      'title_ar': 'مطر',
      'title_original': 'Rain',
      'cover_version': '4',
    };
    final client = HtmlCatalog(
      worker: Isolate.run,
      onCover: (s, b, c) => covers.add(c),
      load: (url, {source}) async {
        calls.add(url);
        return switch (url.path) {
          '/api/novels' => jsonEncode([
            card,
            {'slug': 'light', 'title_ar': 'نور', 'title_original': 'Light'},
          ]),
          '/api/novel/rain' => jsonEncode({
            ...card,
            'description': 'Sky',
            'author': 'علي',
          }),
          '/api/novel/rain/chapters' =>
            url.queryParameters['offset'] == '0'
                ? jsonEncode({
                    'chapters': List.generate(
                      100,
                      (n) => {'id': '${n + 1}.0', 'title': 'Part ${n + 1}'},
                    ),
                    'hasMore': true,
                  })
                : jsonEncode({
                    'chapters': [
                      {'id': repeated ? 1 : 101, 'title': 'End'},
                      {'id': 102, 'locked': true, 'title': 'Locked'},
                    ],
                    'hasMore': partial,
                  }),
          '/novels/rain/chapters/101' => '<article class="reader-content"><p>Light</p><p class="sr-only">Skip</p><p class="hidden">Ad</p><p>Sky</p></article>',
          _ => fail('Unexpected request $url'),
        };
      },
    );
    expect((await client.browse(site, '', 2)).length, 2);
    final book = (await client.browse(site, 'RAI', 2)).single;
    expect(book.title, 'مطر');
    expect((await client.browse(site, 'مطر', 2)).single, book);
    expect(calls.every((u) => u.query == 'limit=50&page=2'), isTrue);
    final info = await client.details(site, book);
    expect(info.book.title, 'مطر | Rain');
    expect(info.book.author, 'علي');
    expect(info.summary, 'Sky');
    expect(covers.last.path, '/api/novel/rain/cover');
    expect(covers.last.query, 'v=4');
    expect(calls.last.query, 'offset=100&limit=100');
    expect(info.chapters.length, 101);
    expect(await client.read(site, info.chapters.last), 'Light\n\nSky');
    repeated = true;
    await expectLater(client.details(site, book), failure);
    repeated = false;
    partial = true;
    await expectLater(client.details(site, book), failure);
  });
}
