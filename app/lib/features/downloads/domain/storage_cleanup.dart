import '../../library/domain/library.dart';

typedef LibraryClearCounts = ({int books, int chapters, int archived});

enum LibraryClearIssue { changed, backup, busy, protected, storage, limit }

final class LibraryClearFailure implements Exception {
  const LibraryClearFailure(this.issue, this.cause);
  final LibraryClearIssue issue;
  final Object cause;
}

abstract interface class LibraryClearStore {
  Future<LibraryClearCounts?> clearAfterBackup({
    required bool Function() active,
    required Future<bool> Function() selectBackup,
    required Future<bool> Function(LibraryClearCounts counts) approve,
  });
}

abstract interface class StorageMaintenance {
  Future<StoragePreview> allDownloadsPreview();
  Future<int> clearAllDownloads(String previewId);
  Future<Book?> Function({required String extension}) get importBook;
  Future<int> coverCacheSize({required bool clear});
  Future<void> reindex({required bool categories, required bool approved});
}

/// Offline totals include local-only chapters. Only mapped copies can be removed.
typedef StorageItem = ({
  Book book,
  bool linked,
  int offline,
  int removable,
  int readRemovable,
});

typedef StoragePage = ({
  int books,
  int chapters,
  int linked,
  int offline,
  int reclaimable,
  int protectedChapters,
  List<StorageItem> items,
  String? nextCursor,
});

/// Keep the scope and engine approval together throughout confirmation.
typedef StoragePreview = ({
  int? bookId,
  bool onlyReadChapters,
  String? bookTitle,
  int books,
  int chapters,
  String previewId,
});

abstract interface class StorageCleanup {
  Future<StoragePage> storagePage({String? cursor, int limit = 128});

  Future<StoragePreview> storagePreview({
    int? bookId,
    required bool onlyReadChapters,
  });

  Future<int> storageCleanup(StoragePreview preview);
}

typedef CategoryReset = ({
  String previewId,
  int categories,
  int rules,
  int assignments,
  bool hasDefault,
  bool undo,
});

abstract interface class CategoryResetStore {
  Future<CategoryReset> reviewCategories();
  Future<void> applyCategories(CategoryReset review);
}
