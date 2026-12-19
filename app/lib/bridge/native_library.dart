import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import '../features/downloads/domain/linked_library.dart';
import '../features/downloads/domain/source_covers.dart';
import '../features/library/domain/chapter_health.dart';
import '../features/library/domain/library.dart';
import '../features/library/domain/shelf/shelf_mutations.dart';
import '../features/storage/domain/destination.dart';
import '../features/sources/domain/source.dart';
import 'api_client.dart' as api;
import 'wire.dart' as wire;
import 'engine.dart';
import 'picked_file.dart';
import 'platform_paths.dart';
import '../features/library/domain/notebook.dart';
import '../features/migration/domain/migration.dart';
import '../features/statistics/domain/statistics.dart';

part 'native_statistics.dart';
part 'native_notebook.dart';
part 'native_sources.dart';
part 'native_shelf.dart';

LinkedLibrary createLibrary() => NativeLibrary();

class NativeLibrary
    with _NativeNotebook, _NativeSources, _NativeStatistics, _NativeShelf
    implements
        LinkedLibrary,
        BackupArchive,
        RestorableBackupArchive,
        CoverRenderer {
  NativeLibrary({this.database});
  final String? database;
  Future<String>? _location;

  /// After pending operations finish, release cached handles for this path.
  Future<void> releaseIdleConnections() async =>
      api.releaseIdleLibrary(db: await _db);

  Future<String> _open() async {
    await ensureEngine();
    return database ?? await libraryDatabasePath();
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

  @override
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
    return withPickedFile(
      file,
      snapshot: false,
      local: importPath,
      bytes: (name, data) async =>
          _book(await api.importUpload(db: await _db, name: name, bytes: data)),
    );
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
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final db = await _db;
    final issues = <ChapterHealthIssue>[];
    var start = 0;
    var total = 0;
    var missing = 0;
    var scanned = 0;
    while (cancelled?.call() != true) {
      final page = await api.chapterHealth(db: db, id: id, start: start);
      if (cancelled?.call() == true) break;
      final next = page.nextIndex;
      if (start != 0 &&
          (page.totalChapters != total || page.missingOffline != missing)) {
        throw StateError('Chapter availability changed during the scan.');
      }
      total = page.totalChapters;
      missing = page.missingOffline;
      scanned += page.scannedChapters;
      if (next == null ? scanned != total - missing : next <= start) {
        throw StateError('The chapter scan returned an inconsistent page.');
      }
      for (final issue in page.issues) {
        issues.add(
          ChapterHealthIssue(
            index: issue.index,
            title: issue.title,
            kind: ChapterIssueKind.values.byName(issue.kind),
            detail: issue.detail,
            canRepair: issue.canRepair,
          ),
        );
      }
      onProgress?.call(scanned, total - missing);
      if (next == null) break;
      start = next;
    }
    return ChapterHealthReport(
      totalChapters: total,
      scannedChapters: scanned,
      missingOffline: missing,
      issues: List.unmodifiable(issues),
    );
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
    return kIsWeb || saved != null;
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
    return withPickedFile(
      file,
      snapshot: true,
      local: (path) => restorePath(path, approve),
      bytes: (name, data) => restoreBytes(name, data, approve),
    );
  }

  // Keep backup preview and apply tied to one immutable, bounded selection.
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

  @override
  Future<BackupReport?> restoreBytes(
    String name,
    List<int> bytes,
    Future<bool> Function(BackupReport) approve,
  ) async {
    Future<BackupReport> run(bool apply) async {
      final result = await api.restoreBackupUpload(
        db: await _db,
        name: name,
        bytes: bytes,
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

  @override
  Future<Uint8List> thumbnail(Uint8List bytes) async {
    await _db;
    return api.coverThumbnail(bytes: bytes);
  }

  @override
  Future<Uint8List> backupBytes() async => api.backupLibrary(db: await _db);
  @override
  Future<bool> backup() async {
    final data = await backupBytes();
    final date = DateTime.now().toIso8601String().substring(0, 10);
    return kIsWeb ||
        (await FilePicker.saveFile(
              fileName: 'NextReader-$date.nrb',
              bytes: data,
              mimeType: 'application/octet-stream',
            )) !=
            null;
  }
}
