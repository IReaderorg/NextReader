part of 'native_library.dart';

mixin _NativeShelf implements ShelfMutations {
  Future<String> get _db;
  @override
  Future<String?> markShelfRead(List<int> bookIds, bool read) async =>
      api.markShelfRead(db: await _db, bookIds: bookIds, read: read);
  @override
  Future<bool> restoreShelfRead(String undo) async =>
      api.restoreShelfRead(db: await _db, token: undo);
  @override
  Future<void> changeShelfCategories(
    List<int> bookIds,
    List<int> added,
    List<int> removed,
  ) async => api.changeShelfCategories(
    db: await _db,
    bookIds: bookIds,
    added: added,
    removed: removed,
  );
  @override
  Future<void> unfileShelf(List<int> bookIds) async =>
      api.unfileShelf(db: await _db, bookIds: bookIds);
}
