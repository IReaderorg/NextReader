import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/preview.dart';

import '../sources/fixtures.dart';
import 'queue_probe.dart';

class Store implements SourceRepository {
  @override
  Future<List<InstalledSource>> load() async => [];
  @override
  Future<void> save(List<InstalledSource> entries) async {}
}

class TestCatalog implements Catalog {
  final book = (
    title: 'Waves',
    author: 'Artist',
    url: Uri.parse('https://novels.example.org/tide'),
  );
  final chapters = [
    for (final name in ['Spring', 'Summer'])
      (title: name, url: Uri.parse('https://novels.example.org/tide/$name')),
  ];
  BookDetails get current =>
      (book: book, summary: 'Salt.', chapters: chapters.toList());
  final started = Completer<void>();
  final release = Completer<void>();
  final calls = <String>[];
  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => [book];
  @override
  Future<BookDetails> details(Source source, RemoteBook book) async => current;
  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    calls.add(chapter.title);
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    return 'Read ${chapter.title}';
  }
}

void main() {
  test('refresh updates enabled books only and eviction excludes the pending chapter', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final store = QueueProbe();
    final linked = SourceLibrary(library, registry, catalog, store);
    addTearDown(linked.dispose);
    final book = await linked.save(source, catalog.current, catalog.chapters);
    expect(store.adds.single.$2, [0, 1]);
    expect(catalog.calls, isEmpty);
    catalog.release.complete();
    await linked.readNow(book.id, 1, () => true);
    await library.linkSource('removed', catalog.current);
    catalog.chapters.add((
      title: 'Later',
      url: catalog.book.url.resolve('later'),
    ));
    final report = await linked.refreshAll();
    expect(report.added, 1);
    expect(report.failed, 1);
    expect((await library.linkedBook(book.id))!.details.chapters, hasLength(3));
    await linked.evict(book.id, 0);
    expect(store.excludes.single.$1, book.id);
    expect(store.excludes.single.$2, [0]);
    final chapters = await library.contents(book.id);
    expect(chapters.first.available, isFalse);
    expect(chapters[1].available, isTrue);
    expect(chapters.last.available, isFalse);
  });
  test('add without network, request just one chapter, revoke, then retry and refresh', () async {
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final store = QueueProbe();
    final linked = SourceLibrary(library, registry, catalog, store);
    addTearDown(linked.dispose);
    final book = await linked.save(source, catalog.current, []);
    expect(book.count, 2);
    expect(catalog.calls, isEmpty);
    expect((await library.contents(book.id)).first.available, isFalse);
    await linked.save(source, catalog.current, [catalog.chapters.last]);
    expect(store.adds.single.$2, [1]);
    expect(catalog.calls, isEmpty);
    final reading = linked.readNow(book.id, 1, () => true);
    await catalog.started.future;
    await registry.enable(source.id, false);
    catalog.release.complete();
    await expectLater(reading, throwsA(isA<SourceFailure>()));
    expect((await library.contents(book.id)).last.available, isFalse);
    await registry.enable(source.id, true);
    await linked.readNow(book.id, 1, () => true);
    expect(catalog.calls, ['Summer', 'Summer']);
    expect((await library.read(book.id, 1)).text, 'Read Summer');
    await linked.save(source, catalog.current, [catalog.chapters.last]);
    expect(store.adds.last.$2, [1]);
    expect(catalog.calls, hasLength(2));
    catalog.chapters.insert(0, (
      title: 'Winter',
      url: catalog.book.url.resolve('winter'),
    ));
    expect(await linked.refresh(book.id), 1);
    expect((await library.contents(book.id)).last.title, 'Winter');
    expect((await library.books()).single.count, 3);
    await linked.evict(book.id, 1);
    expect((await library.contents(book.id)).last.available, isFalse);
    expect((await library.contents(book.id))[1].available, isFalse);
  });
}
