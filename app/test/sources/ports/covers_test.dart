import 'dart:isolate';
import 'dart:typed_data';

import 'package:nextreader/features/sources/data/html_catalog.dart';

import '../port_fixtures.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'madara_fixtures.dart';

void main() {
  final source = decodeSources(madaraIndex).sources.first;
  final url = source.base.resolve('/cover');
  const png = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13];
  const jpeg = [255, 216, 255, 224, 0, 16, 74, 70, 73, 70];
  final failure = throwsA(isA<SourceFailure>());

  test('only safe listing and details cover candidates return from the parser worker', () async {
    final images = <(Source, Uri, Uri)>[];
    String detailImage = '/large.png';
    final catalog = HtmlCatalog(
      worker: <T>(T Function() task) => Isolate.run(task),
      onCover: (s, book, image) => images.add((s, book, image)),
      load: (uri, {source}) async {
        if (uri.path.startsWith('/story/')) {
          return '$details$chapters<div class="summary_image"><a><img src="data:image/svg+xml,..." data-src="$detailImage"></a></div>';
        }
        return listing.replaceFirst(
          '<h2',
          '<img data-src="/small.png" src="/placeholder.png"><h2',
        );
      },
    );
    final book = (await catalog.browse(source, '', 1)).single;
    await catalog.details(source, book);
    for (final rejected in [
      'http://${url.host}/',
      'https://user@${url.host}/',
      '//other.org/a.png',
      'javascript:void(0)',
      '/hidden.png#fragment',
      '',
    ]) {
      detailImage = rejected;
      await catalog.details(source, book);
    }
    expect(images, [
      (source, book.url, source.base.resolve('/small.png')),
      (source, book.url, source.base.resolve('/large.png')),
    ]);
  });

  test('individual ports use reviewed selectors and discard unrelated images', () async {
    final editions = decodeSources('[$drama,$glace]').sources;
    for (final item in editions) {
      final images = <Uri>[];
      final detail = item.name == 'MyDramaNovel'
          ? '<div class="td-module-thumb"><span data-img-url="/chosen.jpg"></span></div><div class="tdb_loop_2"><div class="entry-title"><a href="/story/1">Chapter</a></div></div>'
          : '<div class="su-row"><div><div><img src="/chosen.jpg"></div></div></div><div class="chpt"><a href="/chapter">Chapter</a></div>';
      final catalog = HtmlCatalog(
        load: (uri, {source}) async => '<img src="/ad.jpg">$detail',
        onCover: (s, b, i) => images.add(i),
      );
      await catalog.details(item, (
        title: 'Story',
        author: '',
        url: item.base.resolve('/story/'),
      ));
      expect(images, [item.base.resolve('/chosen.jpg')]);
    }
  });

  test(
    'cover transport sends no credentials and requires same-origin PNG or JPEG',
    () async {
      var count = 0;
      Future<Uint8List> fetch(String type, List<int> data, {Uri? link}) =>
          SourceHttp(
            createClient: () => MockClient((request) async {
              count++;
              expect(request.method, 'GET');
              expect(request.headers.containsKey('cookie'), isFalse);
              expect(request.headers.containsKey('authorization'), isFalse);
              return http.Response.bytes(
                data,
                200,
                headers: {'content-type': type},
              );
            }),
          ).getImage(link ?? url, source: source);
      expect(await fetch('image/png', png), png);
      expect(await fetch('IMAGE/JPEG; charset=binary', jpeg), jpeg);
      for (final (type, data) in [
        ('image/png', jpeg),
        ('image/jpeg', png),
        ('image/svg+xml', png),
        ('image/png', [137]),
        ('text/html', '<html/>'.codeUnits),
      ]) {
        await expectLater(fetch(type, data), failure);
      }
      for (final link in [
        'http://${url.host}/',
        'https://user@${url.host}/',
        'https://elsewhere.org/',
        'https://${url.host}:500/',
      ]) {
        await expectLater(
          fetch('image/png', png, link: Uri.parse(link)),
          failure,
        );
      }
      expect(count, 7);
    },
  );

  test('covers enforce the 4 MiB cap before and during streaming and reject redirected origins', () async {
    const limit = 4 * 1024 * 1024;
    var requests = 0, reads = 0;
    Stream<List<int>> bytes() async* {
      reads++;
      yield png;
      yield Uint8List(limit - png.length + 1);
      fail('read after overflow');
    }

    Future<Uint8List> get(http.StreamedResponse response) => SourceHttp(
      createClient: () => MockClient.streaming((request, body) async {
        requests++;
        return response;
      }),
    ).getImage(url, source: source);
    for (final size in [limit + 1, null, 12]) {
      await expectLater(
        get(
          http.StreamedResponse(
            bytes(),
            200,
            contentLength: size,
            headers: {'content-type': 'image/png'},
          ),
        ),
        failure,
      );
    }
    await expectLater(
      get(
        http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://elsewhere.org/image.png'},
        ),
      ),
      failure,
    );
    expect(requests, 4);
    expect(reads, 2);
  });
}
