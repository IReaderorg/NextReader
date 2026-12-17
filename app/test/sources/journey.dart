import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';

import 'fixtures.dart';

Future<void> main() async {
  final source = decodeSources(sourceJson).sources.single;
  final catalog = HtmlCatalog(
    load: (uri, {source}) async => switch (uri.path) {
      '/popular/1' => '<article><a href="/book"><h2>Glass</h2></a><p class="author">A. Poet</p></article><article><a href="https://other.org"><h2>Unsafe</h2></a></article>',
      '/book' => '<h1 id="summary">Story</h1><li class="chapter"><a href="/read/1">First</a></li>',
      '/read/1' => '<div id="prose"><p>The &amp; moon</p><script>danger()</script><p>At night.</p></div>',
      _ => throw StateError(uri.toString()),
    },
  );
  final book = (await catalog.browse(source, '', 1)).single;
  if (book.title != 'Glass' || book.author != 'A. Poet') {
    throw StateError('metadata');
  }
  final detail = await catalog.details(source, book);
  if (detail.summary != 'Story' || detail.chapters.single.title != 'First') {
    throw StateError('chapters');
  }
  final text = await catalog.read(source, detail.chapters.single);
  if (text != 'The & moon\n\nAt night.') {
    throw StateError('chapter text: $text');
  }
}
