import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/preview.dart';

import '../sources/fixtures.dart';
import 'queue_probe.dart';
import 'source_library_test.dart' show Store, TestCatalog;

class _PausedCatalog extends TestCatalog {
  final arrived = [Completer<void>(), Completer<void>()];
  final resume = [Completer<void>(), Completer<void>()];
  int requests = 0;

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    final index = requests++;
    arrived[index].complete();
    await resume[index].future;
    return current;
  }
}

void main() {
  test(
    'overlapping refreshes count each inserted chapter exactly once',
    () async {
      final library = PreviewLibrary(empty: true);
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = _PausedCatalog();
      final service = SourceLibrary(library, registry, catalog, QueueProbe());
      addTearDown(service.dispose);
      final book = await library.linkSource(testSource.id, catalog.current);
      catalog.chapters.add((
        title: 'Afterword',
        uploadedAtMs: null,
        url: catalog.book.url.resolve('later'),
      ));

      final first = service.refresh(book.id);
      await catalog.arrived[0].future;
      final second = service.refresh(book.id);
      await catalog.arrived[1].future;
      catalog.resume[0].complete();
      expect(await first, 1);
      catalog.resume[1].complete();
      expect(await second, 0);
      expect((await library.contents(book.id)), hasLength(3));
    },
  );
}
