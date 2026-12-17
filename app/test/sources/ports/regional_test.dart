import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const catalogIndex = r'''[
{"pkg":"ireader.jaomix.ru","id":6614572977670855607,"apk":"ireader-ru-jaomix-v2.1.apk","name":"Jaomix","code":1,"version":"2.1","description":"","nsfw":false,"lang":"ru"},
{"pkg":"ireader.leafstudio.en","id":1363176977577976580,"apk":"ireader-en-leafstudio-v2.1.apk","name":"LeafStudio","code":1,"version":"2.1","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.novelhall.en","id":8288303759567562418,"apk":"ireader-en-novelhall-v2.1.apk","name":"NovelHall","code":1,"version":"2.1","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.rewayahfans.ar","id":3980836936578107254,"apk":"ireader-ar-rewayahfans-v2.5.apk","name":"Rewayahfans","code":5,"version":"2.5","description":"","nsfw":false,"lang":"ar"},
{"pkg":"ireader.rewayatfans.ar","id":3083109954792853783,"apk":"ireader-ar-rewayatfans-v2.3.apk","name":"Rewayatfans","code":3,"version":"2.3","description":"روايات فانز - ترجمة روايات الويب","nsfw":false,"lang":"ar"}
]''';

const _book = '<a title="Coast" href="/book/">Coast</a>';
const _part = '<a title="Part" href="/chapter/">Part</a>';
const _arabIndex =
    '<div class="entry-content"><figure class="wp-block-image"><figcaption class="wp-element-caption">$_book</figcaption></figure></div>';
const _samples = {
  'Jaomix': (
    index:
        '<div class="block-home"><div class="one"><div class="img-home">$_book</div></div></div>',
    details:
        '<div class="desc-book"><h1>Coast</h1></div><div id="info-book"><p>Автор: Robin</p></div><div id="desc-tab">Rain</div><div class="title">$_part</div>',
    text: '<div class="entry-content"><div class="adblock-service">Spam</div><p>Blue <a>water</a></p></div>',
    page: '/?searchrn&sortby=topweek&gpage=1',
    search: '/?searchrn=Sea&but=Поиск по названию&sortby=upd&gpage=1',
    author: 'Robin',
    summary: 'Rain',
  ),
  'LeafStudio': (
    index: '<a class="novel-item" href="/book/"><p class="novel-item-title">Coast</p></a>',
    details: '<h1 class="title">Coast</h1><div class="desc_div"><p>Rain</p></div><a class="paid_chap chap" href="/locked">Pay</a><a class="free_chap chap" href="/chapter/">Part</a>',
    text: '<article><p class="chapter_content">Blue water</p></article>',
    page: '/novels',
    search: '/novels?search=Sea&type=&language=&status=&sort=',
    author: '',
    summary: 'Rain',
  ),
  'NovelHall': (
    index:
        '<ul><li class="btm">$_book</li></ul><table><tr><td>1</td><td>$_book</td></tr></table>',
    details:
        '<div class="book-info"><h1>Coast</h1></div><div class="total"><span>Author： Robin</span></div><div class="intro">Rain</div><div id="morelist"><ul><li>$_part</li></ul></div>',
    text: '<div id="htmlContent">Blue water</div>',
    page: '/all2022-1.html',
    search: '/index.php?s=so&module=book&keyword=Sea',
    author: 'Robin',
    summary: 'Rain',
  ),
  'Rewayatfans': (
    index: _arabIndex,
    details: '<h1>Coast</h1><div class="has-huge-font-size">$_part</div>',
    text: '<div class="entry-content"><p>Blue water</p></div>',
    page: '/',
    search: '/page/1/?s=Sea',
    author: '',
    summary: '',
  ),
  'Rewayahfans': (
    index: _arabIndex,
    details:
        '<div class="entry-content"><p>Lead</p><h2 class="has-large-font-size">Book</h2><p>Rain</p><div class="crowdsignal-vote-wrapper"></div><p>Vote</p></div><div class="has-medium-font-size">$_part</div>',
    text: '<div class="entry-content"><p>Ad</p><div class="wp-block-spacer"></div><p>Blue water</p></div>',
    page: '/',
    search: '/page/1/?s=Sea',
    author: '',
    summary: 'Rain',
  ),
};
void main() {
  final sources = decodeSources(catalogIndex).sources;
  test('regional HTML editions survive exact metadata storage', () {
    expect(sources.map((s) => s.name), unorderedEquals(_samples.keys));
    expect(
      decodeSources(encodeSources(sources)).sources.map((s) => s.id),
      sources.map((s) => s.id),
    );
  });
  for (final source in sources) {
    test(
      '${source.name} preserves public chapter text, bylines and summary boundaries',
      () async {
        final fixture = _samples[source.name]!;
        final requests = <Uri>[];
        final catalog = HtmlCatalog(
          load: (url, {source}) async {
            requests.add(url);
            return switch (url.path) {
              '/book/' => fixture.details,
              '/chapter/' => fixture.text,
              _ => fixture.index,
            };
          },
        );
        final book = (await catalog.browse(source, '', 1)).single;
        expect(book.title, 'Coast');
        expect(requests.last, source.base.resolve(fixture.page));
        expect((await catalog.browse(source, 'Sea', 1)).single, book);
        expect(requests.last, source.base.resolve(fixture.search));
        final info = await catalog.details(source, book);
        expect(info.book.author, fixture.author);
        expect(info.summary, fixture.summary);
        expect(info.chapters.single.title, 'Part');
        expect(await catalog.read(source, info.chapters.first), 'Blue water');
      },
    );
  }
  test(
    'Arabic media cards resolve an approved permalink and preserve order',
    () async {
      final source = sources.firstWhere((s) => s.name == 'Rewayahfans');
      final catalog = HtmlCatalog(
        load: (url, {source}) async => '<figure class="wp-block-media-text__media"><img data-permalink="/red-coast/"></figure>',
      );
      final book = (await catalog.browseOrdered(
        source,
        SourceOrder.latest,
        1,
      )).single;
      expect(book.title, 'red coast');
      expect(book.url.path, '/red-coast/');
    },
  );
}
