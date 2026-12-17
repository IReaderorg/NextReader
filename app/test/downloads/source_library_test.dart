import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/preview.dart';

import '../sources/fixtures.dart';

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
  test(
    'refresh updates enabled books only and eviction supersedes late downloads',
    () async {
      final registry = SourceRegistry(Store());
      final source = decodeSources(sourceJson).sources.single;
      await registry.install([source], null);
      final library = PreviewLibrary(empty: true);
      final catalog = TestCatalog();
      final linked = SourceLibrary(
        library,
        registry,
        catalog,
        QueuePreferences(null),
      );
      addTearDown(linked.dispose);
      final book = await linked.save(source, catalog.current, catalog.chapters);
      await catalog.started.future;
      await library.linkSource('removed', catalog.current);
      catalog.chapters.add((
        title: 'Later',
        url: catalog.book.url.resolve('later'),
      ));
      final report = await linked.refreshAll();
      expect(report.added, 1);
      expect(report.failed, 1);
      expect(
        (await library.linkedBook(book.id))!.details.chapters,
        hasLength(3),
      );
      await linked.evict(book.id, 0);
      catalog.release.complete();
      await linked.queue.idle();
      final chapters = await library.contents(book.id);
      expect(chapters.first.available, isFalse);
      expect(chapters[1].available, isTrue);
      expect(chapters.last.available, isFalse);
    },
  );
  test('add without network, request just one chapter, revoke, then retry and refresh', () async {
    final registry = SourceRegistry(Store());
    final source = decodeSources(sourceJson).sources.single;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final linked = SourceLibrary(
      library,
      registry,
      catalog,
      QueuePreferences(null),
    );
    addTearDown(linked.dispose);
    final book = await linked.save(source, catalog.current, []);
    expect(book.count, 2);
    expect(catalog.calls, isEmpty);
    expect((await library.contents(book.id)).first.available, isFalse);
    await linked.save(source, catalog.current, [catalog.chapters.last]);
    await catalog.started.future;
    await registry.enable(source.id, false);
    catalog.release.complete();
    await linked.queue.idle();
    expect(linked.queue.jobs.single.state, DownloadState.failed);
    expect((await library.contents(book.id)).last.available, isFalse);
    await registry.enable(source.id, true);
    await linked.queue.resume(book.id);
    await linked.queue.idle();
    expect(linked.queue.jobs, isEmpty);
    expect(catalog.calls, ['Summer', 'Summer']);
    expect((await library.read(book.id, 1)).text, 'Read Summer');
    await linked.save(source, catalog.current, [catalog.chapters.last]);
    await linked.queue.idle();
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
