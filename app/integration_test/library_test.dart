import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nextreader/bridge/native_library.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'highlights anchor to original UTF-16 ranges and flags change atomically',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('nextreader-notes-');
      addTearDown(() => dir.delete(recursive: true));
      final db = '${dir.path}/library.sqlite3';
      final repo = NativeLibrary(database: db);
      const text = '🌿 Bright rain. Light rain.';
      final book = await repo.saveBook('Tea', 'Wise', [
        (title: 'Leaves', text: text),
        (title: 'Seeds', text: 'Rain.'),
      ]);
      final first = text.indexOf('rain');
      final note = await repo.annotate(
        book.id,
        0,
        first,
        first + 4,
        'rain',
        'A day',
        2,
      );
      expect(note.quote, 'rain');
      expect(note.status, isNull);
      final reopened = NativeLibrary(database: db);
      final edited = await reopened.editNote(note, 'Rainy day', 1);
      expect(edited.revision, greaterThan(note.revision));
      await expectLater(reopened.deleteNote(note), throwsA(anything));
      expect((await reopened.notes(book.id)).single.note, 'Rainy day');
      final results = await reopened.searchText(book.id, 'RAIN', limit: 2);
      expect(results.hits.first.start, first);
      expect(results.hits, hasLength(2));
      final more = await reopened.searchText(
        book.id,
        'RAIN',
        from: results.next!,
      );
      expect(more.hits.single.index, 1);
      await reopened.changeChapters(
        book.id,
        [0, 1],
        read: true,
        bookmarked: true,
      );
      await expectLater(
        reopened.changeChapters(
          book.id,
          [0, 7],
          read: false,
          bookmarked: false,
        ),
        throwsA(anything),
      );
      expect(
        (await reopened.contents(book.id))
            .every((c) => c.wasRead && c.bookmarked),
        isTrue,
      );
      await reopened.deleteNote(edited);
      expect(await reopened.notes(book.id), isEmpty);
    },
  );
  testWidgets('native import survives reopening and removal of the original', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('nextreader-test-');
    addTearDown(() => dir.delete(recursive: true));
    final db = '${dir.path}/library.sqlite3';
    final library = NativeLibrary(database: db);
    final source = File('${dir.path}/Tide.txt');
    await source.writeAsString(
      'Chapter 1\nThe first tide.\nChapter 2\nThe second tide.',
    );
    expect(await library.books(), isEmpty);
    final book = await library.importPath(source.path);
    await source.delete();
    await library.position(book.id, 1, .5);
    await library.bookmark(book.id, 1, true);
    final reopened = NativeLibrary(database: db);
    expect((await reopened.books()).single.progress, .5);
    expect((await reopened.contents(book.id)).last.bookmarked, isTrue);
    expect((await reopened.read(book.id, 1)).text, 'The second tide.');
    final shelf = await reopened.createCollection('Train', bookId: book.id);
    expect(await reopened.members(shelf), {book.id});
    expect((await reopened.activity(history: true, offset: 0)).first.index, 1);
    final snapshot = File('${dir.path}/export.nrb');
    await snapshot.writeAsBytes(await reopened.backupBytes());
    final destination = NativeLibrary(database: '${dir.path}/recovered.sqlite');
    expect(
      await destination.restorePath(snapshot.path, (report) async => false),
      isNull,
    );
    expect(await destination.books(), isEmpty);
    final result = await destination.restorePath(
      snapshot.path,
      (report) async => report.added == 1,
    );
    expect(result?.added, 1);
    expect((await destination.collections()).single.name, 'Train');
    final restored = (await destination.books()).single;
    expect(restored.progress, .5);
    expect((await destination.contents(restored.id)).last.bookmarked, isTrue);
  });

  testWidgets('source updates preserve previously downloaded chapters by URL', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('nextreader-linked-');
    addTearDown(() => dir.delete(recursive: true));
    final db = '${dir.path}/library.sqlite3';
    final native = NativeLibrary(database: db);
    final url = Uri.parse('https://fiction.example.org/river/');
    final book = (title: 'River', author: 'Author', url: url);
    final first = (title: 'Spring', url: url.resolve('spring'));
    final second = (title: 'Summer', url: url.resolve('summer'));
    final source = '-8910629616352283624';
    final saved = await native.linkSource(source, (
      book: book,
      summary: 'Seasons',
      chapters: [first],
    ));
    expect(saved.downloaded, 0);
    await native.storeDownload(saved.id, first.url, 'Rain and clouds.');
    await native.position(saved.id, 0, 0.6);
    await native.bookmark(saved.id, 0, true);
    final reopened = NativeLibrary(database: db);
    final refreshed = await reopened.linkSource(source, (
      book: book,
      summary: 'Seasons',
      chapters: [second, first],
    ));
    expect(refreshed.id, saved.id);
    expect(await reopened.linkedIds(), [saved.id]);
    final linked = (await reopened.linkedBook(saved.id))!;
    expect(linked.sourceId, source);
    expect(linked.details.book, book);
    expect(linked.details.chapters, [first, second]);
    expect(refreshed.progress, 0.6);
    expect((await reopened.read(saved.id, 0)).text, 'Rain and clouds.');
    expect((await reopened.contents(saved.id)).last.available, isFalse);
    final archive = File('${dir.path}/linked.nrb');
    await archive.writeAsBytes(await reopened.backupBytes());
    final restored = NativeLibrary(database: '${dir.path}/restored.sqlite3');
    await restored.restorePath(archive.path, (plan) async => plan.added == 1);
    final id = (await restored.linkedIds()).single;
    expect((await restored.linkedBook(id))!.details.chapters, [first, second]);
    expect((await restored.read(id, 0)).text, 'Rain and clouds.');
    await restored.evictDownload(id, first.url);
    final evicted = (await restored.contents(id)).first;
    expect(evicted.available, isFalse);
    expect(evicted.bookmarked, isTrue);
    expect((await restored.books()).single.progress, 0.6);
    await restored.remove(id);
    expect(await restored.linkedIds(), isEmpty);
  });
}
