import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/use_cases.dart';

import 'port_fixtures.dart';

void main() {
  test('MyDramaNovel searches a single complete catalog, follows bounded in-book chapter pages and reads only chapter text', () async {
    final source = decodeSources(drama).sources.single;
    final requested = <String>[];
    final catalog = HtmlCatalog(
      load: (uri, {source}) async {
        requested.add(uri.toString());
        return switch (uri.path) {
          '/novels/' =>
            """
          <div class="td-ct-wrap">
            ${List.generate(260, (i) => '<a class="td-ct-item" href="/other-$i/"><span class="td-ct-item-name">Extra $i</span></a>').join()}
            <a class="td-ct-item" href="/sample/"><span class="td-ct-item-name">A Lantern</span><span>3</span></a>
            <a class="td-ct-item" href="https://outside.example.org"><span class="td-ct-item-name">Lantern</span></a>
          </div>""",
          '/sample/' =>
            """
          <h1 class="tdb-title-text">A Lantern (revised)</h1>
          <div class="tdb_category_description"><p>Series<br>Author: An Author</p><p>Short summary</p></div>
          <div class="td-big-grid-flex"><h2 class="entry-title"><a href="/sample/1">Opening</a></h2></div>
          <div class="tdb_loop_2"><h3 class="entry-title"><a href="/sample/2">Middle</a></h3>
          <h3 class="entry-title"><a href="/other/1">Another series</a></h3></div>
          <aside class="entry-title"><a href="/sample/footer">Footer</a></aside>
          <div class="page-nav"><a aria-label="next-page" href="/sample/page/2/">Next</a></div>
          """,
          '/sample/page/2/' =>
            """
          <div class="tdb_loop_2"><h3 class="entry-title"><a href="/sample/2">Duplicate</a></h3>
          <h3 class="entry-title"><a href="/sample/3">End</a></h3></div>
          <div class="page-nav"><a aria-label="next-page" href="/sample/page/2/">Repeated</a></div>""",
          '/sample/3' => '<div class="tdb_single_content td-post-content"><p>Final <b>line.</b></p><p>After.</p></div><p>Unrelated.</p>',
          _ => throw StateError(uri.toString()),
        };
      },
    );
    final result = await FindBooks(catalog)([source], ' LANTERN ', 1);
    expect(result.hasNext, isFalse);
    expect(result.matches.single.book.title, 'A Lantern');
    expect(requested.single, 'https://mydramanovel.com/novels/');
    final detail = await catalog.details(source, result.matches.single.book);
    expect(detail.chapters.map((c) => c.title), ['Opening', 'Middle', 'End']);
    expect(detail.summary, contains('Short summary'));
    expect(detail.summary, contains('Author: An Author'));
    expect(detail.book.author, 'An Author');
    expect(detail.book.title, 'A Lantern (revised)');
    expect(
      await catalog.read(source, detail.chapters.last),
      'Final line.\n\nAfter.',
    );
    expect(requested.length, 4);
  });
  test(
    'NovelDeGlace matches its one-page catalog and preserves chapter order',
    () async {
      final source = decodeSources(glace).sources.single;
      final catalog = HtmlCatalog(
        load: (uri, {source}) async => switch (uri.path) {
          '/roman/' => '<article><h2><a href="/roman/a">La Lune</a></h2></article><article><h2><a href="/roman/b">Autre</a></h2></article>',
          '/roman/a' => '<div data-title="Synopsis">Résumé</div><div class="chpt"><a href="/chapitre/un">Un</a><span class="partie-chapitre"><a href="/chapitre/deux">Deux</a></span></div>',
          '/chapitre/un' => '<div class="chapter-content"><p>Une <em>ligne</em></p><p>Fin</p></div><p>Footer</p>',
          _ => throw StateError(uri.toString()),
        },
      );
      final book = (await catalog.browse(source, 'lune', 1)).single;
      final detail = await catalog.details(source, book);
      expect(detail.summary, 'Résumé');
      expect(detail.book.title, 'La Lune');
      expect(detail.chapters.map((c) => c.title), ['Un', 'Deux']);
      expect(
        await catalog.read(source, detail.chapters.first),
        'Une ligne\n\nFin',
      );
      expect((await FindBooks(catalog)([source], '', 2)).matches, isEmpty);
    },
  );
}
