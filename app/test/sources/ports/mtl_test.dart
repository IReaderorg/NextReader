import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.mtlnovelen.en","id":8534701682490653111,"apk":"ireader-en-mtlnovelen-v2.2.apk","name":"MtlNovelEn","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.mtlnoveles.es","id":1239644387367325472,"apk":"ireader-es-mtlnoveles-v2.2.apk","name":"MtlNovelEs","code":2,"version":"2.2","description":"","nsfw":false,"lang":"es"},
{"pkg":"ireader.mtlnovelfr.fr","id":8224812544459805883,"apk":"ireader-fr-mtlnovelfr-v2.2.apk","name":"MtlNovelFr","code":2,"version":"2.2","description":"","nsfw":false,"lang":"fr"},
{"pkg":"ireader.mtlnovelin.in","id":1158147437730880777,"apk":"ireader-in-mtlnovelin-v2.2.apk","name":"MtlNovelIn","code":2,"version":"2.2","description":"","nsfw":false,"lang":"in"}
]''';

const index =
    '<div class="box"><a class="list-title" aria-label="Orchid" href="/book/orchid/">Read</a><amp-img class="list-img" src="/cover.png"></amp-img></div>';
const details =
    '<h1 class="entry-title">Orchid and Rose</h1><div id="author"><a>Rain</a></div><div class="desc"><p>At noon.</p></div>';
const chapters =
    '<div class="ch-list"><p><a href="/book/orchid/2">Night</a><a href="/book/orchid/1">Dawn</a></p></div>';
const text =
    '<h1 class="main-title">Dawn</h1><div class="par"><p>Petals</p><p>Leaves</p></div>';

void main() {
  final sources = decodeSources(catalogIndex).sources;
  test(
    'MTL editions keep the locale origin isolated during concurrent searches',
    () async {
      expect(sources, hasLength(4));
      final responses = <String, Uri>{};
      final catalog = HtmlCatalog(
        worker: <T>(T Function() task) => Isolate.run(task),
        onCover: (s, book, image) => responses[s.id] = image,
        load: (uri, {source}) async {
          expect(uri.origin, source!.base.origin);
          expect(uri.path, '/wp-admin/admin-ajax.php');
          expect(uri.queryParameters, {
            'action': 'autosuggest',
            'q': 'A & 雪',
            '__amp_source_origin': 'https://www.mtlnovels.com',
          });
          final book = {
            'title': '<b>Orchid</b> &amp; Rose',
            'permalink': '/book/orchid/',
            'cn': 'Rain',
            'thumbnail': '/large.jpg',
          };
          return jsonEncode({
            'items': [
              {
                'results': [
                  book,
                  {...book, 'permalink': 'https://outside.org/book/'},
                  book,
                ],
              },
            ],
          });
        },
      );
      final books = await Future.wait(
        sources.map((source) => catalog.browse(source, 'A & 雪', 1)),
      );
      for (final (i, items) in books.indexed) {
        final source = sources[i];
        expect(items.single.title, 'Orchid & Rose');
        expect(items.single.author, 'Rain');
        expect(items.single.url.origin, source.base.origin);
        expect(responses[source.id], source.base.resolve('/large.jpg'));
      }
    },
  );
  for (final source in sources) {
    test(
      '${source.name} reads numbered latest results and the dedicated chapter page in order',
      () async {
        final catalog = HtmlCatalog(
          load: (uri, {source}) async {
            if (uri.path == '/novel-list/') {
              expect(uri.queryParameters, {
                'orderby': 'date',
                'order': 'desc',
                'status': 'all',
                'pg': '2',
              });
              return index;
            }
            return switch (uri.path) {
              '/book/orchid/' => details,
              '/book/orchid/chapter-list/' => chapters,
              '/book/orchid/1' => text,
              _ => fail('unexpected request'),
            };
          },
        );
        final book = (await catalog.browse(source, '', 2)).single;
        expect(book.title, 'Orchid');
        final info = await catalog.details(source, book);
        expect(info.book.title, 'Orchid and Rose');
        expect(info.summary, 'At noon.');
        expect(info.chapters.map((c) => c.title), ['Dawn', 'Night']);
        expect(
          await catalog.read(source, info.chapters.first),
          'Dawn\n\nPetals\n\nLeaves',
        );
      },
    );
  }
  test(
    'rejects malformed, oversized and deeply nested search payloads',
    () async {
      for (final raw in [
        'bad',
        '{"items":{}}',
        jsonEncode({
          'items': [
            {'results': List.filled(251, <String, String>{})},
          ],
        }),
        '{"items":[],"x":${'[' * 80}0${']' * 80}}',
        '{"items":[],"x":"${'x' * (2 * 1024 * 1024)}"}',
      ]) {
        final catalog = HtmlCatalog(load: (uri, {source}) async => raw);
        await expectLater(
          catalog.browse(sources.first, 'orchid', 1),
          throwsA(isA<SourceFailure>()),
        );
      }
    },
  );
}
