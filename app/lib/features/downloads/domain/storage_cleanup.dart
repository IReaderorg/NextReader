import '../../library/domain/library.dart';

abstract interface class StorageMaintenance {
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
