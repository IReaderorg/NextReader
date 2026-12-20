part of 'native_library.dart';

mixin _NativeStorage implements StorageCleanup {
  Future<String> get _db;
  Book _book(wire.BookSummary book);

  @override
  Future<StoragePage> storagePage({String? cursor, int limit = 128}) =>
      checkedDownload(() async {
        final page = await api.storageList(
          db: await _db,
          cursor: cursor,
          limit: limit,
        );
        return (
          books: page.books,
          chapters: page.chapters,
          linked: page.linked,
          offline: page.offline,
          reclaimable: page.reclaimable,
          protectedChapters: page.protectedChapters,
          items: List<StorageItem>.unmodifiable([
            for (final item in page.items)
              (
                book: _book(item.book),
                linked: item.linked,
                offline: item.book.downloaded,
                removable: item.removable,
                readRemovable: item.readRemovable,
              ),
          ]),
          nextCursor: page.nextCursor,
        );
      });

  @override
  Future<StoragePreview> storagePreview({
    int? bookId,
    required bool onlyReadChapters,
  }) => checkedDownload(() async {
    final preview = await api.storagePreview(
      db: await _db,
      bookId: bookId,
      onlyReadChapters: onlyReadChapters,
    );
    return (
      bookId: bookId,
      onlyReadChapters: onlyReadChapters,
      bookTitle: preview.bookTitle,
      books: preview.books,
      chapters: preview.chapters,
      previewId: preview.previewId,
    );
  });

  @override
  Future<int> storageCleanup(StoragePreview preview) => checkedDownload(
    () async => api.storageCleanup(
      db: await _db,
      bookId: preview.bookId,
      onlyReadChapters: preview.onlyReadChapters,
      previewId: preview.previewId,
    ),
  );
}
