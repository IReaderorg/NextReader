import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.sunovels.ar","id":4644508340445345656,"apk":"ireader-ar-sunovels-v2.5.apk","name":"Sunovels","code":5,"version":"2.5","description":"","nsfw":false,"lang":"ar"}
]''';

void main() {
  final site = decodeSources(catalogIndex).sources.single;
  final failure = throwsA(isA<SourceFailure>());

  test('Sunovels checks chapter page bounds and title order without loading script content', () async {
    final requests = <Uri>[];
    final images = <Uri>[];
    var mode = 'normal';
    final catalog = HtmlCatalog(
      onCover: (s, b, i) => images.add(i),
      load: (uri, {source}) async {
        requests.add(uri);
        if (uri.path == '/novel/storm') {
          if (uri.hasQuery) {
            expect(uri.queryParameters['activeTab'], 'chapters');
            final n = int.parse(uri.queryParameters['page']!);
            if (n > 1) fail('Unexpected chapter page');
            final chapter = n == 0 || mode == 'repeated' ? 12 : 1;
            return '''<ul class="chaptersList">
             <li><a title="الفصل $chapter" href="/novel/storm/$chapter"></a></li>
             <li><a title="Other" href="/novel/foreign/5"></a></li>
           </ul><ul class="pagination">
             <li><a aria-label="Page 2">${mode == 'large' ? 33 : 2}</a></li>
           </ul>''';
          }
          return '''<meta property="og:title" content="رواية العاصفة 12">
           <meta name="description" content="وصف">
           <meta property="og:image" content="/uploads/b.jpg">''';
        }
        if (uri.path.startsWith('/novel/storm/')) {
          return '''<h2>الفصل 1</h2>
           <div class="chapter-content"><p>شمس الروايات</p><p>سطر جديد</p>
           <p class="d-none">Hidden</p><p>© copyright</p></div>''';
        }
        return '''<li class="list-item"><a href="/novel/storm">
        <h4>العاصفة</h4><img data-src="/uploads/a.jpg"></a></li>
        <li class="list-item"><a href="https://example.org/novel/x"><h4>Wrong</h4></a></li>''';
      },
    );
    final book = (await catalog.browse(site, '', 1)).single;
    expect(requests.last.queryParameters, {'page': '0'});
    expect(
      (await catalog.browseOrdered(site, SourceOrder.completed, 2)).single,
      book,
    );
    expect(requests.last.queryParameters, {'page': '1', 'status': 'Completed'});
    expect((await catalog.browse(site, 'الليل & البحر', 1)).single, book);
    expect(requests.last.queryParameters, {'title': 'الليل & البحر'});
    final detail = await catalog.details(site, book);
    expect(detail.book.title, 'العاصفة');
    expect(detail.summary, 'وصف');
    expect(images.first.path, '/uploads/a.jpg');
    expect(images.last.path, '/uploads/b.jpg');
    expect(detail.chapters.map((c) => c.title), ['الفصل 1', 'الفصل 12']);
    expect(
      await catalog.read(site, detail.chapters.first),
      'الفصل 1\n\nسطر جديد',
    );
    for (final bad in ['large', 'repeated']) {
      mode = bad;
      await expectLater(catalog.details(site, book), failure);
    }
  });
}
