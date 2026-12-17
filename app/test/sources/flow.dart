import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/use_cases.dart';

import 'fixtures.dart';

Future<void> main() async {
  final source = decodeSources(sourceJson).sources.single;
  final broken = decodeSources(
    sourceJson.replaceAll('novels.example.org', 'unavailable.example.org'),
  ).sources.single;
  final catalog = HtmlCatalog(
    load: (uri, {source}) async {
      if (uri.host == broken.base.host) throw const SourceFailure('offline');
      if (uri.path == '/search') {
        return '<article><a href="/book"><h2>Glass</h2></a></article>';
      }
      if (uri.path == '/first') return '<div id="prose">First</div>';
      throw const SourceFailure('missing');
    },
  );
  final result = await FindBooks(catalog)([broken, source], 'Glass', 1);
  if (result.matches.single.book.title != 'Glass' ||
      result.errors.length != 1) {
    throw StateError('A broken source hid working search results');
  }
  var saved = 0;
  Future<void> persist(
    String title,
    String author,
    List<SavedChapter> chapters,
  ) async {
    saved += chapters.length;
  }

  final save = SaveOffline(catalog, persist);
  final first = (title: 'First', url: source.base.resolve('/first'));
  final missing = (title: 'Missing', url: source.base.resolve('/missing'));
  final hit = result.matches.single;
  try {
    await save(hit, [first, missing], progress: (_) {}, cancelled: () => false);
    throw StateError('partial success');
  } on SourceFailure {
    if (saved != 0) throw StateError('wrote partial copy');
  }
  await save(hit, [first], progress: (_) {}, cancelled: () => false);
  if (saved != 1) throw StateError('did not save');
}
