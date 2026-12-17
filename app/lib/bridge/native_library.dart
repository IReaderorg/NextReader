import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../features/library/domain/library.dart';
import 'generated/api.dart' as api;
import 'generated/domain.dart' as wire;
import 'generated/frb_generated.dart';

LibraryRepository createLibrary() => NativeLibrary();

class NativeLibrary implements LibraryRepository {
  NativeLibrary({this.database});
  final String? database;
  static Future<void>? _initialized;
  Future<String>? _location;

  Future<String> _open() async {
    try {
      await (_initialized ??= RustLib.init());
    } catch (_) {
      _initialized = null;
      rethrow;
    }
    return database ??
        path.join(
          (await getApplicationSupportDirectory()).path,
          'library.sqlite3',
        );
  }

  Future<String> get _db async {
    try {
      return await (_location ??= _open());
    } catch (_) {
      _location = null;
      rethrow;
    }
  }

  Book _book(wire.BookSummary value) => Book(
    id: value.id,
    title: value.title,
    author: value.author,
    count: value.chapterCount,
    chapter: value.chapter,
    progress: value.progress,
    hasCover: value.hasCover,
    favorite: value.favorite,
    lastRead: value.lastRead,
  );

  @override
  Future<List<Book>> books() async =>
      (await api.listBooks(db: await _db)).map(_book).toList();

  @override
  Future<Book?> importBook() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['txt', 'md', 'epub'],
    );
    if (file == null) return null;
    final local = file.path;
    if (local != null) return importPath(local);
    // Android's document provider may return a content URI rather than a file.
    final temp = await (await getTemporaryDirectory()).createTemp('book-');
    try {
      final copy = File(path.join(temp.path, path.basename(file.name)));
      var bytes = 0;
      await file
          .readAsByteStream()
          .map<List<int>>((part) {
            bytes += part.length;
            if (bytes > 128 * 1024 * 1024) {
              throw const FormatException('File exceeds 128 MiB.');
            }
            return part;
          })
          .pipe(copy.openWrite());
      return await importPath(copy.path);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<Book> importPath(String file) async =>
      _book(await api.importFile(db: await _db, path: file));

  @override
  Future<Book> saveBook(
    String title,
    String author,
    List<Chapter> chapters,
  ) async => _book(
    await api.saveBook(
      db: await _db,
      title: title,
      author: author,
      chapters: [
        for (final ch in chapters) wire.Chapter(title: ch.title, text: ch.text),
      ],
    ),
  );

  @override
  Future<Uint8List?> cover(int id) async => api.cover(db: await _db, id: id);

  @override
  Future<List<ChapterInfo>> contents(int id) async => [
    for (final ch in await api.contents(db: await _db, id: id))
      (title: ch.title, bookmarked: ch.bookmarked),
  ];

  @override
  Future<Chapter> read(int id, int chapter) async {
    final value = await api.readChapter(db: await _db, id: id, index: chapter);
    return (title: value.title, text: value.text);
  }

  @override
  Future<void> position(int id, int chapter, double progress) async => api
      .setPosition(db: await _db, id: id, index: chapter, progress: progress);

  @override
  Future<void> bookmark(int id, int chapter, bool value) async =>
      api.bookmark(db: await _db, id: id, index: chapter, value: value);

  @override
  Future<void> favorite(int id, bool value) async =>
      api.setFavorite(db: await _db, id: id, value: value);

  @override
  Future<void> remove(int id) async => api.removeBook(db: await _db, id: id);

  @override
  Future<bool> export(Book book) async {
    final bytes = await api.exportBook(db: await _db, id: book.id);
    final title = book.title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    final saved = await FilePicker.saveFile(
      fileName: '$title.epub',
      bytes: bytes,
      mimeType: 'application/epub+zip',
    );
    return saved != null;
  }
}
