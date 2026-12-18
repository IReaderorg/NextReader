import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.wuxiaworld.en","id":6540843430852844328,"apk":"ireader-en-wuxiaworld-v2.4.apk","name":"Wuxiaworld","code":4,"version":"2.4","description":"","nsfw":false,"lang":"en"}
]''';

void main() {
  test('Wuxiaworld reads active, free public books without requesting gated or foreign chapters', () async {
    final site = decodeSources(catalogIndex).sources.single;
    final failure = throwsA(isA<SourceFailure>());
    final calls = <Uri>[], covers = <Uri>[];
    const row = {
      'name': 'Winter',
      'slug': 'winter',
      'authorName': 'Lin',
      'isFree': true,
      'active': true,
      'coverUrl': '/light.jpg',
    };
    var onlyRestricted = false;
    final catalog = HtmlCatalog(
      worker: Isolate.run,
      onCover: (site, book, image) => covers.add(image),
      load: (uri, {source}) async {
        calls.add(uri);
        return switch (uri.path) {
          '/api/novels' || '/api/novels/search' => jsonEncode({
            'items': [
              row,
              {...row, 'isFree': false, 'slug': 'paid'},
              {...row, 'active': false, 'slug': 'inactive'},
              {...row, 'slug': '../profile'},
              {...row, 'isFree': null, 'slug': 'unclear'},
            ],
          }),
          '/novel/winter' =>
            """
          <div><h1 class="MuiTypography-root">Winter light</h1><div class="mx-auto text-center my-0">Lin</div></div>
          <div class="fr-view prose"><p>Moonlit valley</p><p>More</p></div>
          <div class="MuiGrid-container"><div class="MuiGrid-root"><img src="#placeholder"></div></div>
          <div class="MuiCollapse-root MuiCollapse-vertical MuiCollapse-entered ww-c4sutr">
           <div><div><div><div><div><div>
             ${onlyRestricted ? '' : '<a href="/novel/winter/w-1"><span><span>First</span></span></a>'}
             <a href="/novel/winter/w-2" aria-disabled="true"><span><span>Locked</span></span></a>
             <a href="/novel/other/w-3"><span><span>Other book</span></span></a>
             <a href="//another.test/novel/winter/w-4"><span><span>Offsite</span></span></a>
           </div></div></div></div></div></div>
          </div>
       """,
          '/novel/winter/w-1' => '<h4 class="MuiTypography-root MuiTypography-h4"><span>First</span></h4><div class="max-w-none"><p>Snow</p><p>Ice</p></div>',
          _ => fail('Unexpected request $uri'),
        };
      },
    );
    final book = (await catalog.browse(site, '', 1)).single;
    expect(book.author, 'Lin');
    expect((await catalog.browse(site, 'Ice & snow', 1)).single, book);
    expect(calls.last.queryParameters, {'query': 'Ice & snow'});
    final info = await catalog.details(site, book);
    expect(info.book.title, 'Winter light');
    expect(info.book.author, 'Lin');
    expect(info.summary, 'Moonlit valley');
    expect(covers.map((u) => u.path), ['/light.jpg', '/light.jpg']);
    expect(info.chapters.single.title, 'First');
    expect(
      await catalog.read(site, info.chapters.single),
      'First\n\nSnow\n\nIce',
    );
    onlyRestricted = true;
    await expectLater(catalog.details(site, book), failure);
    expect(calls.last.path, '/novel/winter');
  });
}
