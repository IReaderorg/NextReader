import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/preview.dart';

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
    'a paused refresh waits before the request and can be cancelled',
    () async {
      final library = PreviewLibrary(empty: true);
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = _PausedCatalog();
      final service = SourceLibrary(library, registry, catalog, QueueProbe());
      addTearDown(service.dispose);
      await library.linkSource(testSource.id, catalog.current);
      for (final stop in [true, false]) {
        var cancelled = false;
        final paused = Completer<void>();
        final gate = Completer<void>();
        final update = service.refreshAll(
          cancelled: () => cancelled,
          waitIfPaused: () {
            if (gate.isCompleted) return null;
            paused.complete();
            return gate.future;
          },
        );
        await paused.future;
        expect(catalog.requests, 0);
        cancelled = stop;
        gate.complete();
        if (!stop) {
          await catalog.arrived.first.future;
          catalog.resume.first.complete();
        }
        expect((await update).checked, stop ? 0 : 1);
        expect(catalog.requests, stop ? 0 : 1);
      }
    },
  );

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
