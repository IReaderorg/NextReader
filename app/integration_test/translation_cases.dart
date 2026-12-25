import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';

const _original = '🌊 Harbor footbridge 海';
const _translated = '🌊 Puente del puerto';
const _timestamp = 1700000000123;

SavedTranslation _entry(
  int bookId, {
  int index = 0,
  String text = _translated,
}) => SavedTranslation(
  bookId: bookId,
  chapterIndex: index,
  title: 'Tide',
  sourceLang: 'en',
  targetLang: 'es',
  text: text,
  updatedAtMs: _timestamp + index,
);

void translationTests() {
  group('Translation storage', () {
    late Directory dir;
    late NativeLibrary library;
    late EngineSavedTranslationRepository saved;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nextreader-translations-');
      addTearDown(() => dir.delete(recursive: true));
      library = NativeLibrary(database: '${dir.path}/library.sqlite3');
      addTearDown(library.releaseIdleConnections);
      saved = EngineSavedTranslationRepository(database: library.database);
    });

    testWidgets('persists source identity, UTF-16 counts, and scoped deletes', (
      tester,
    ) async {
      final book = await library.saveBook('Sea', 'Ada', [
        (title: 'Tide', text: _original),
        (title: 'Sunrise', text: 'At dawn.'),
      ]);
      final other = await library.saveBook('Land', 'Ada', [
        (title: 'Pier', text: 'The pier.'),
      ]);
      await saved.save(_entry(book.id), original: _original);
      await saved.save(
        _entry(book.id, index: 1, text: 'Al amanecer.'),
        original: 'At dawn.',
      );
      await saved.save(
        _entry(other.id, text: 'El muelle.'),
        original: 'The pier.',
      );
      await library.releaseIdleConnections();
      final reopened = EngineSavedTranslationRepository(
        database: library.database,
      );
      final current = await reopened.load(book.id, 0);
      expect(current!.text, _translated);
      expect(current.sourceHash, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(current.updatedAtMs, _timestamp);
      final summaries = await reopened.list(bookId: book.id);
      expect(summaries.map((item) => item.chapterIndex), [1, 0]);
      expect(summaries.last.charCount, _translated.length);
      expect(summaries.last.updatedAtMs, _timestamp);
      expect(summaries.last.sourceLang, 'en');
      expect(summaries.last.targetLang, 'es');
      expect(await reopened.list(), hasLength(3));
      await reopened.save(_entry(book.id, text: 'Marea'), original: _original);
      expect((await reopened.load(book.id, 0))!.text, 'Marea');
      expect(await reopened.list(bookId: book.id), hasLength(2));
      await reopened.delete(book.id, chapterIndex: 1);
      expect(await reopened.load(book.id, 1), isNull);
      expect(await reopened.list(bookId: book.id), hasLength(1));
      await reopened.delete(book.id);
      expect((await reopened.list()).single.bookId, other.id);
      await library.remove(other.id);
      expect(await reopened.list(), isEmpty);
    });

    testWidgets('reader excludes a stale translation and rejects a late save', (
      tester,
    ) async {
      final page = Uri.parse('https://fiction.example.org/sea/');
      final chapter = (
        title: 'Tide',
        uploadedAtMs: null,
        url: page.resolve('tide'),
      );
      final book = await library.linkSource('-8910629616352283624', (
        book: (title: 'Sea', author: 'Ada', url: page),
        genres: null,
        publicationStatus: null,
        summary: 'Seasons',
        chapters: [chapter],
      ));
      Future<int> revision() async =>
          (await library.linkedBook(book.id))!.revision;
      await library.storeLinked(
        book.id,
        await revision(),
        0,
        chapter.url,
        _original,
      );
      await saved.save(_entry(book.id), original: _original);
      expect((await saved.load(book.id, 0))!.text, _translated);
      final first = await library.openReading(book.id, 0);
      expect(first.translation, _translated);
      expect(first.reading.original.text, _original);
      expect(first.position, isNotNull);
      expect(first.translationUnavailable, isFalse);
      await library.evictLinked(book.id, await revision(), [chapter.url]);
      expect(await saved.load(book.id, 0), isNull);
      await library.storeLinked(
        book.id,
        await revision(),
        0,
        chapter.url,
        'Changed',
      );
      expect(await saved.load(book.id, 0), isNull);
      final replaced = await library.openReading(book.id, 0);
      expect(replaced.reading.original.text, 'Changed');
      expect(replaced.translation, isNull);
      expect(replaced.translationUnavailable, isFalse);
      await expectLater(
        saved.save(_entry(book.id, text: 'Late result'), original: _original),
        throwsA(anything),
      );
      expect(
        (await saved.load(book.id, 0, matching: false))!.text,
        _translated,
      );
      await saved.save(_entry(book.id, text: 'Nuevo'), original: 'Changed');
      expect((await saved.load(book.id, 0))!.text, 'Nuevo');
      expect((await library.openReading(book.id, 0)).translation, 'Nuevo');
    });

    testWidgets('upgrades old files once and leaves malformed files intact', (
      tester,
    ) async {
      final book = await library.saveBook('Sea', 'Ada', [
        (title: 'Tide', text: _original),
        (title: 'Sunrise', text: 'At dawn.'),
      ]);
      final folder = await Directory('${dir.path}/translations/${book.id}')
          .create(recursive: true);
      final legacy = File('${folder.path}/0.json');
      final invalid = File('${folder.path}/1.json');
      final json = jsonEncode({
        'bookId': book.id,
        'chapterIndex': 0,
        'title': 'Tide',
        'sourceLang': 'en',
        'targetLang': 'es',
        'sourceHash': '7c036a594ef76b12:22',
        'text': _translated,
        'updatedAtMs': _timestamp,
      });
      await legacy.writeAsString(json);
      await invalid.writeAsString('{');
      expect((await saved.load(book.id, 0))!.text, _translated);
      expect((await saved.list()).single.charCount, _translated.length);
      expect(await legacy.exists(), isFalse);
      expect(await invalid.readAsString(), '{');
      await saved.delete(book.id);
      await legacy.writeAsString(json);
      await library.releaseIdleConnections();
      expect(await saved.list(), isEmpty);
      expect(await legacy.readAsString(), json);
    });

    testWidgets('backup restore links translations to the destination book', (
      tester,
    ) async {
      final book = await library.saveBook('Sea', 'Ada', [
        (title: 'Tide', text: _original),
      ]);
      await saved.save(_entry(book.id), original: _original);
      final archive = File('${dir.path}/translated.nrb');
      await archive.writeAsBytes(await library.backupBytes());
      final restored = NativeLibrary(database: '${dir.path}/restored.sqlite3');
      addTearDown(restored.releaseIdleConnections);
      await restored.saveBook('River', 'Ada', [
        (title: 'Water', text: 'Stream.'),
      ]);
      await restored.restorePath(archive.path, (plan) async => plan.added == 1);
      final restoredBook = (await restored.books()).singleWhere(
        (b) => b.title == 'Sea',
      );
      expect(restoredBook.id, isNot(book.id));
      final repository = EngineSavedTranslationRepository(
        database: restored.database,
      );
      expect((await repository.load(restoredBook.id, 0))!.text, _translated);
      expect(await repository.list(bookId: book.id), isEmpty);
    });
  });
}
