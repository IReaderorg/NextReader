import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../features/downloads/domain/linked_library.dart';
import '../features/library/domain/library.dart';
import '../features/sources/domain/source.dart';
import 'generated/domain/linked.dart' as linked;
import 'generated/api.dart' as api;
import 'generated/domain.dart' as wire;
import 'generated/frb_generated.dart';
import 'generated/domain/annotations.dart' as annotations;
import '../features/library/domain/notebook.dart';

part 'native_notebook.dart';

LinkedLibrary createLibrary() => NativeLibrary();

class NativeLibrary with _NativeNotebook implements LinkedLibrary {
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

  @override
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
    unread: value.unread,
    downloaded: value.downloaded,
    chapter: value.chapter,
    progress: value.progress,
    hasCover: value.hasCover,
    favorite: value.favorite,
    lastRead: value.lastRead,
  );

  @override
  Future<Book> linkSource(String sourceId, BookDetails details) async => _book(
    await api.linkSourceBook(
      db: await _db,
      details: linked.LinkedDetails(
        sourceId: sourceId,
        bookUrl: details.book.url.toString(),
        title: details.book.title,
        author: details.book.author,
        synopsis: details.summary,
        chapters: [
          for (final chapter in details.chapters)
            linked.LinkedChapter(
              title: chapter.title,
              url: chapter.url.toString(),
            ),
        ],
      ),
    ),
  );

  @override
  Future<LinkedBook?> linkedBook(int id) async {
    final saved = await api.linkedBook(db: await _db, id: id);
    if (saved == null) return null;
    return (
      sourceId: saved.sourceId,
      details: (
        book: (
          title: saved.title,
          author: saved.author,
          url: Uri.parse(saved.bookUrl),
        ),
        summary: saved.synopsis,
        chapters: List<RemoteChapter>.unmodifiable([
          for (final chapter in saved.chapters)
            (title: chapter.title, url: Uri.parse(chapter.url)),
        ]),
      ),
    );
  }

  @override
  Future<List<int>> linkedIds() async => api.linkedIds(db: await _db);

  @override
  Future<void> storeDownload(int id, Uri url, String text) async =>
      api.storeDownload(db: await _db, id: id, url: url.toString(), text: text);

  @override
  Future<int> evictChapters(int id, List<Uri> urls) async => api.evictChapters(
    db: await _db,
    bookId: id,
    urls: [for (final url in urls) url.toString()],
  );

  @override
  Future<void> evictDownload(int id, Uri url) async =>
      api.evictDownload(db: await _db, id: id, url: url.toString());

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
  }) async => [
    for (final row in await api.libraryActivity(
      db: await _db,
      history: history,
      offset: offset,
      limit: limit,
    ))
      (
        bookId: row.bookId,
        index: row.index,
        title: row.title,
        time: row.time,
        available: row.available,
        wasRead: row.wasRead,
      ),
  ];
  @override
  Future<void> clearHistory({int? id}) async =>
      api.clearHistory(db: await _db, id: id);
  @override
  Future<void> markRead(int id, int index, bool value) async =>
      api.markAsRead(db: await _db, id: id, index: index, value: value);

  @override
  Future<List<Book>> books() async =>
      (await api.listBooks(db: await _db)).map(_book).toList();

  @override
  Future<Book?> importBook() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['txt', 'md', 'epub', 'pdf'],
    );
    if (file == null) return null;
    return _withFile(file, importPath);
  }

  // Keep backup preview and apply tied to one immutable, bounded selection.
  Future<T> _withFile<T>(
    PlatformFile file,
    Future<T> Function(String) use, {
    bool snapshot = false,
  }) async {
    final local = file.path;
    if (!snapshot && local != null && !local.startsWith('content:')) {
      return use(local);
    }
    // Android's document provider may return a content URI rather than a file.
    final temp = await (await getTemporaryDirectory()).createTemp('book-');
    try {
      final original = path
          .basename(file.name)
          .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
      if (original.isEmpty || original == '.' || original == '..') {
        throw const FormatException('Invalid file name.');
      }
      final safeName = snapshot
          ? (path.extension(original).toLowerCase() == '.nrb'
                ? 'snapshot.nrb'
                : 'snapshot.backup')
          : original;
      final copy = File(path.join(temp.path, safeName));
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
      return await use(copy.path);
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
      (
        title: ch.title,
        bookmarked: ch.bookmarked,
        available: ch.available,
        wasRead: ch.wasRead,
      ),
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

  @override
  Future<List<Collection>> collections() async => [
    for (final c in await api.categories(db: await _db))
      Collection(c.id, c.name),
  ];

  @override
  Future<Set<int>> members(int category) async =>
      (await api.categoryBooks(db: await _db, category: category)).toSet();

  @override
  Future<int> createCollection(String name, {int? bookId}) async =>
      api.createCategory(db: await _db, name: name, bookId: bookId);
  @override
  Future<Set<int>> bookCollections(int id) async =>
      (await api.categoriesForBook(db: await _db, id: id)).toSet();
  @override
  Future<void> assign(int category, int id, bool value) async => api
      .setMembership(db: await _db, category: category, id: id, value: value);
  @override
  Future<void> deleteCollection(int category) async =>
      api.deleteCategory(db: await _db, category: category);

  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async {
    final file = await FilePicker.pickFile(
      dialogTitle: 'IReader or NextReader backup',
    );
    if (file == null) return null;
    return _withFile(
      file,
      (path) => restorePath(path, approve),
      snapshot: true,
    );
  }

  Future<BackupReport?> restorePath(
    String path,
    Future<bool> Function(BackupReport) approve,
  ) async {
    Future<BackupReport> run(bool apply) async {
      final result = await api.restoreBackup(
        db: await _db,
        path: path,
        apply: apply,
      );
      return (
        added: result.added,
        duplicates: result.duplicates,
        unavailable: result.unavailable,
        warnings: result.warnings,
      );
    }

    final plan = await run(false);
    if (!await approve(plan)) return null;
    return run(true);
  }

  Future<Uint8List> backupBytes() async => api.backupLibrary(db: await _db);
  @override
  Future<bool> backup() async {
    final data = await backupBytes();
    final date = DateTime.now().toIso8601String().substring(0, 10);
    return (await FilePicker.saveFile(
          fileName: 'NextReader-$date.nrb',
          bytes: data,
          mimeType: 'application/octet-stream',
        )) !=
        null;
  }
}
