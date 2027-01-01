import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/downloads/domain/source_covers.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/security/presentation/covered_art.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/catalog_cover.dart';
import 'package:omnira/preview.dart';

import '../sources/fixtures.dart';
import '../support/artwork.dart';
import 'queue_probe.dart' show QueueProbe;
import 'source_library_test.dart' show Store, TestCatalog;

const _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _Previews extends QueueProbe implements CoverRenderer {
  _Previews(this.preview);
  final Future<Uint8List?> Function(Uri) preview;
  final calls = <Uri>[];

  @override
  Future<Uint8List?> coverPreview(Source source, Uri image) {
    expect(source, same(testSource));
    calls.add(image);
    return preview(image);
  }
}

void main() {
  test(
    'browse previews use opaque book keys and validate the image separately',
    () async {
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final previews = _Previews((_) async => Uint8List.fromList([42]));
      final covers = SourceCovers(
        (_, _) async => fail('unexpected full image'),
      );
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        previews,
        covers: covers,
      );
      addTearDown(service.dispose);
      final book = Uri.parse('demo-series');
      final image = source.base.resolve('art/1.png');
      covers.remember(source, book, image);
      covers.remember(source, book, Uri.parse('http://127.0.0.1/art'));
      expect(covers.imageFor(source, book), image);
      expect(
        covers.imageFor(source, source.base.resolve('demo-series')),
        isNull,
      );
      expect(await service.previewCover(source, book), [42]);
      expect(previews.calls, [image]);
    },
  );

  test('a newly visible card can reclaim a full offscreen queue', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final gate = Completer<void>();
    final previews = _Previews((image) async {
      await gate.future;
      return Uint8List.fromList([int.parse(image.pathSegments.last)]);
    });
    final covers = SourceCovers((_, _) async => fail('unexpected full image'));
    final service = SourceLibrary(
      PreviewLibrary(),
      registry,
      TestCatalog(),
      previews,
      covers: covers,
    );
    addTearDown(service.dispose);
    Uri book(int i) => source.base.resolve('books/$i');
    for (var i = 0; i < 138; i++) {
      covers.remember(source, book(i), source.base.resolve('art/$i'));
    }
    var visible = true;
    final pending = [
      for (var i = 0; i < 136; i++)
        service.previewCover(source, book(i), visible: () => visible),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(await service.previewCover(source, book(136)), isNull);
    visible = false;
    final fresh = service.previewCover(source, book(137));
    await Future<void>.delayed(Duration.zero);
    expect(previews.calls, hasLength(8));
    gate.complete();
    expect(await fresh, [137]);
    expect(await Future.wait(pending), everyElement(isNull));
    expect(previews.calls, hasLength(9));
  });

  test('a late listing cannot replace a different installation’s image', () {
    final covers = SourceCovers((_, _) async => fail('lookup must be local'));
    final source = testSource;
    final updated = Source(
      id: source.id,
      name: source.name,
      base: source.base,
      language: source.language,
      version: source.version + 1,
      sha256: 'b' * 64,
    );
    final book = source.base.resolve('listing');
    final image = source.base.resolve('new.png');
    covers.remember(updated, book, image);
    covers.remember(source, book, source.base.resolve('old.png'));
    expect(covers.imageFor(updated, book), image);
    for (var i = 0; i < 1024; i++) {
      covers.remember(updated, source.base.resolve('book/$i'), image);
    }
    expect(covers.imageFor(updated, book), isNull);
  });

  test('visible requests coalesce and discard old views without fetching full images', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final gate = Completer<void>();
    final previews = _Previews((url) async {
      await gate.future;
      final id = int.parse(url.pathSegments.last);
      if (id == 0) throw StateError('unavailable');
      return Uint8List.fromList([id, 42]);
    });
    final covers = SourceCovers((_, _) async => fail('unexpected full image'));
    final service = SourceLibrary(
      PreviewLibrary(),
      registry,
      TestCatalog(),
      previews,
      covers: covers,
    );
    addTearDown(service.dispose);
    Uri book(int id) => source.base.resolve('book/$id');
    for (int i = 0; i < 12; i++) {
      covers.remember(source, book(i), source.base.resolve('image/$i'));
    }
    bool visible = true;
    final tasks = [
      for (int i = 1; i < 12; i++)
        service.previewCover(source, book(i), visible: () => visible),
    ];
    final keepFirst = service.previewCover(source, book(1));
    final keepLast = service.previewCover(source, book(11));
    await Future<void>.delayed(Duration.zero);
    expect(previews.calls, hasLength(8));
    visible = false;
    gate.complete();
    expect(await Future.wait(tasks), everyElement(isNull));
    expect(await keepFirst, [1, 42]);
    expect(await keepLast, [11, 42]);
    // book(0) throws, book(11) hits Dart RAM LRU cache with zero extra bridge calls.
    expect(await service.previewCover(source, book(0)), isNull);
    expect(service.cachedCover(source, book(11)), [11, 42]);
    expect(await service.previewCover(source, book(11)), [11, 42]);
    expect(previews.calls, hasLength(10));
  });

  test('multiple libraries never share a response and a revoked session cannot finish', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final covers = SourceCovers(
      (_, _) async => fail('preview cannot request the original'),
    );
    final book = source.base.resolve('book/1');
    covers.remember(source, book, Uri.parse('https://cdn.example.org/art.png'));
    final gate = Completer<Uint8List?>();
    SourceLibrary service(_Previews previews) {
      final value = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        previews,
        covers: covers,
      );
      addTearDown(value.dispose);
      return value;
    }

    final first = service(_Previews((_) => gate.future));
    final second = service(_Previews((_) async => Uint8List.fromList([2])));
    final pending = first.previewCover(source, book);
    expect(await second.previewCover(source, book), [2]);
    await registry.enable(source.id, false);
    await registry.enable(source.id, true);
    gate.complete(Uint8List.fromList([1]));
    expect(await pending, isNull);
    expect(await first.previewCover(source, book), [1]);
  });

  test(
    'a new source session cannot share or publish an old preview or save',
    () async {
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final old = Completer<Uint8List>();
      final covers = SourceCovers((_, _) => old.future);
      final book = source.base.resolve('books/1');
      final image = source.base.resolve('cover.png');
      covers.remember(source, book, image);
      var requests = 0;
      final previews = _Previews((_) async {
        if (++requests == 1) return old.future;
        return Uint8List.fromList([2]);
      });
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        previews,
        covers: covers,
      );
      addTearDown(service.dispose);
      final stale = service.previewCover(source, book);
      final saving = covers.fetch(source, image);
      await Future<void>.delayed(Duration.zero);
      expect(requests, 1);
      covers.sessionChanged(source);
      final fresh = service.previewCover(source, book);
      await Future<void>.delayed(Duration.zero);
      old.complete(Uint8List.fromList([1]));
      expect(await stale, isNull);
      expect(await saving, isNull);
      expect(await fresh, [2]);
      expect(requests, 2);
    },
  );

  testWidgets(
    'session changes clear displayed artwork and retry a failed cover',
    (tester) async {
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final covers = SourceCovers(
        (_, _) async => fail('unexpected full image'),
      );
      final book = source.base.resolve('book/1');
      covers.remember(source, book, source.base.resolve('art.png'));
      final pixel = base64Decode(_pixel);
      final replies = <Uint8List?>[pixel, null, pixel];
      final previews = _Previews((_) async => replies.removeAt(0));
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        previews,
        covers: covers,
      );
      addTearDown(service.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: DownloadScope(
            downloads: service,
            child: Center(
              child: SizedBox(
                width: 94,
                child: CatalogCover(source: source, book: book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CoveredArt), findsOneWidget);
      final previous = tester.element(find.byType(CoveredArt));
      final artwork = find.descendant(
        of: find.byType(CoveredArt),
        matching: bookImages(),
      );
      expect(artwork, findsOneWidget);
      final entry = registry.find(source.id);
      covers.sessionChanged(source);
      await tester.pumpAndSettle();
      // The privacy gate wraps the fallback as well as a loaded image.
      expect(previous.mounted, isFalse);
      expect(artwork, findsNothing);
      expect(bookImages(), findsNothing);
      expect(find.byType(MissingBookCover), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      covers.sessionChanged(source);
      await tester.pumpAndSettle();
      expect(find.byType(CoveredArt), findsOneWidget);
      expect(artwork, findsOneWidget);
      expect(previews.calls, hasLength(3));
      expect(registry.find(source.id), same(entry));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'catalog artwork follows live permission changes and never reloads for layout',
    (tester) async {
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final covers = SourceCovers(
        (_, _) async => fail('unexpected full image'),
      );
      final book = source.base.resolve('book/1');
      covers.remember(source, book, source.base.resolve('art.png'));
      final previews = _Previews((_) async => base64Decode(_pixel));
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        previews,
        covers: covers,
      );
      addTearDown(service.dispose);
      Future<void> resize(double width) async {
        await tester.pumpWidget(
          MaterialApp(
            home: DownloadScope(
              downloads: service,
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Center(
                  child: SizedBox(
                    width: width,
                    child: CatalogCover(source: source, book: book),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await resize(94);
      expect(find.byType(CoveredArt), findsOneWidget);
      final artwork = tester.widget<BookArtwork>(find.byType(BookArtwork));
      expect(artwork.identity.toString(), isNot(contains(source.base.host)));
      await resize(110);
      await resize(145);
      expect(previews.calls, hasLength(1));
      await registry.enable(source.id, false);
      await tester.pumpAndSettle();
      expect(find.byType(CoveredArt), findsNothing);
      expect(find.byType(MissingBookCover), findsOneWidget);
      await registry.enable(source.id, true);
      await tester.pumpAndSettle();
      expect(find.byType(CoveredArt), findsOneWidget);
      expect(previews.calls, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );
  test('a saved book accepts an installed same-origin cover and drops a late revoked response', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final started = Completer<void>();
    final reply = Completer<Uint8List>();
    final requested = <Uri>[];
    final covers = SourceCovers((source, uri) async {
      requested.add(uri);
      if (!started.isCompleted) {
        started.complete();
        return reply.future;
      }
      return Uint8List.fromList([12, 13, 14]);
    });
    final linked = SourceLibrary(
      library,
      registry,
      catalog,
      QueueProbe(),
      covers: covers,
    );
    addTearDown(linked.dispose);
    final url = catalog.book.url;
    final cover = url.resolve('/wave.jpg');
    covers.remember(
      source,
      url,
      Uri.parse('http://127.0.0.1/cover.jpg'),
    );
    final linkedBook = await linked.save(source, catalog.current, []);
    expect(requested, isEmpty);
    covers.remember(source, url, cover);
    final saving = linked.save(
      source,
      catalog.current,
      [],
      existing: (bookId: linkedBook.id, revision: 0),
    );
    await started.future.timeout(const Duration(seconds: 5));
    await registry.enable(source.id, false);
    reply.complete(Uint8List.fromList([2, 3, 4]));
    final saved = await saving;
    expect(requested, [cover]);
    expect(await library.cover(saved.id), isNull);
    await registry.enable(source.id, true);
    covers.remember(source, url, cover);
    await linked.refresh(saved.id);
    expect(await library.cover(saved.id), [12, 13, 14]);
    expect(requested, [cover, cover]);
  });

  test(
    'previously loaded covers bypass busy network queue via RAM LRU and LIFO prioritizes newly visible cards',
    () async {
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final slowGates = <String, Completer<Uint8List?>>{};
      final previews = _Previews((uri) {
        final name = uri.pathSegments.last;
        if (name == 'warm') return Future.value(Uint8List.fromList([99]));
        return slowGates.putIfAbsent(name, Completer<Uint8List?>.new).future;
      });
      final covers = SourceCovers((_, _) async => fail('unexpected full image'));
      final service = SourceLibrary(
        PreviewLibrary(),
        registry,
        TestCatalog(),
        previews,
        covers: covers,
      );
      addTearDown(service.dispose);

      final warmBook = source.base.resolve('books/warm');
      covers.remember(source, warmBook, source.base.resolve('art/warm'));
      expect(await service.previewCover(source, warmBook), [99]);
      expect(service.cachedCover(source, warmBook), [99]);

      // Saturate all 8 active download slots + queue 2 more slow cards.
      for (var i = 0; i < 10; i++) {
        final b = source.base.resolve('books/slow-$i');
        covers.remember(source, b, source.base.resolve('art/slow-$i'));
        unawaited(service.previewCover(source, b));
      }
      await Future<void>.delayed(Duration.zero);
      expect(previews.calls, hasLength(9)); // warm + 8 active slow slots

      // Scrolling back to the already-loaded cover returns IMMEDIATELY without
      // waiting for any of the 8 slow network downloads!
      expect(service.cachedCover(source, warmBook), [99]);
      expect(await service.previewCover(source, warmBook), [99]);
      expect(previews.calls, hasLength(9));

      // A brand-new visible card queued while scrolling jumps ahead (LIFO) as
      // soon as one slot finishes!
      final newestBook = source.base.resolve('books/newest');
      covers.remember(source, newestBook, source.base.resolve('art/newest'));
      final newestFuture = service.previewCover(source, newestBook);
      slowGates['slow-0']!.complete(Uint8List.fromList([0]));
      await Future<void>.delayed(Duration.zero);
      expect(previews.calls.last.pathSegments.last, 'newest');
      slowGates['newest']!.complete(Uint8List.fromList([77]));
      expect(await newestFuture, [77]);

      // Clean up remaining slow gates.
      for (final g in slowGates.values) {
        if (!g.isCompleted) g.complete(null);
      }
    },
  );
}
