import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../platform/backup_schedule.dart';
import '../../library/domain/library.dart';
import '../../storage/domain/destination.dart';
import '../domain/storage_cleanup.dart';
import 'download_errors.dart';

final class EngineStorageMaintenance
    implements StorageMaintenance, CategoryResetStore, LibraryClearStore {
  EngineStorageMaintenance(String? database, this.importBook, this._archive)
    : _database = EngineDatabase(database);

  final CustomBackupRepository _archive;

  @override
  Future<LibraryClearCounts?> clearAfterBackup({
    required bool Function() active,
    required Future<bool> Function() selectBackup,
    required Future<bool> Function(LibraryClearCounts counts) approve,
  }) async {
    if (!active()) return null;
    final saved = await _archive.backupCustom(
      BackupSection.values.toSet(),
      active,
    );
    if (!saved || !active() || !await selectBackup() || !active()) return null;
    try {
      final db = await _database.path;
      if (!active()) return null;
      LibraryClearCounts counts(wire.LibraryClearReview view) =>
          (books: view.books, chapters: view.chapters, archived: view.archived);

      // Both calls must use the same bounded picker snapshot. A missing
      // preview token can never authorize the second operation.
      Future<LibraryClearCounts?> review(
        String name,
        Future<wire.LibraryClearReview> Function(String?) request,
      ) async {
        if (!active()) return null;
        if (!name.toLowerCase().endsWith('.nrb')) {
          throw const LibraryClearFailure(
            LibraryClearIssue.backup,
            FormatException(),
          );
        }
        final preview = await request(null);
        if (!active()) return null;
        if (preview.books == 0) return counts(preview);
        if (preview.previewId.isEmpty ||
            preview.books < 0 ||
            preview.chapters < 0 ||
            preview.archived < 0 ||
            preview.archived > preview.books) {
          throw const LibraryClearFailure(
            LibraryClearIssue.changed,
            FormatException(),
          );
        }
        if (!await approve(counts(preview)) || !active()) return null;
        return platformBackupSchedule.duringRestore<LibraryClearCounts?>(
          () async {
            if (!active()) return null;
            return counts(await request(preview.previewId));
          },
        );
      }

      return await pickLibraryDocument<LibraryClearCounts?>(
        backup: true,
        local: (path) => review(
          path,
          (token) =>
              api.storageClearBooks(db: db, path: path, previewId: token),
        ),
        bytes: (name, bytes) => review(
          name,
          (token) => api.storageClearBooksUpload(
            db: db,
            name: name,
            bytes: bytes,
            previewId: token,
          ),
        ),
      );
    } on LibraryClearFailure {
      rethrow;
    } on BackupScheduleUnconfirmed {
      rethrow;
    } catch (error, stack) {
      final issue = error == RestoreIssue.limit
          ? LibraryClearIssue.limit
          : switch (error.toString()) {
              'libraryClear.changed' => LibraryClearIssue.changed,
              'libraryClear.backup' => LibraryClearIssue.backup,
              'libraryClear.busy' => LibraryClearIssue.busy,
              'libraryClear.protected' => LibraryClearIssue.protected,
              'libraryClear.limit' ||
              'transfer.limit' => LibraryClearIssue.limit,
              _ => LibraryClearIssue.storage,
            };
      Error.throwWithStackTrace(LibraryClearFailure(issue, error), stack);
    }
  }

  @override
  final Future<Book?> Function({required String extension}) importBook;

  final EngineDatabase _database;

  @override
  Future<CategoryReset> reviewCategories() => checkedDownload(() async {
    final result = await api.categoryResetReview(db: await _database.path);
    return (
      previewId: result.previewId,
      categories: result.categories,
      rules: result.rules,
      assignments: result.assignments,
      hasDefault: result.hasDefault,
      undo: result.undo,
    );
  });

  @override
  Future<void> applyCategories(CategoryReset review) => checkedDownload(
    () async => api.categoryResetApply(
      db: await _database.path,
      previewId: review.previewId,
      undo: review.undo,
    ),
  );

  @override
  Future<StoragePreview> allDownloadsPreview() => checkedDownload(() async {
    final preview = await api.storageAllPreview(db: await _database.path);
    return (
      bookId: null,
      onlyReadChapters: false,
      bookTitle: null,
      books: preview.books,
      chapters: preview.chapters,
      previewId: preview.previewId,
    );
  });

  @override
  Future<int> clearAllDownloads(String previewId) => checkedDownload(
    () async =>
        api.storageClearAll(db: await _database.path, previewId: previewId),
  );

  @override
  Future<int> coverCacheSize({required bool clear}) async =>
      api.coverCacheSize(db: await _database.path, clear: clear);

  @override
  Future<void> reindex({
    required bool categories,
    required bool approved,
  }) async => api.storageReindex(
    db: await _database.path,
    categories: categories,
    approved: approved,
  );
}
