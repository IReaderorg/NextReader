/// Whole-selection edits must either all succeed or leave the library unchanged.
/// None of these operations deletes a book, its local files or its source link.
abstract interface class ShelfMutations {
  /// Change chapter read flags only. Keep positions, history and bookmarks.
  /// Return an opaque, single-use undo handle, or null for no changes.
  Future<String?> markShelfRead(List<int> bookIds, bool read);

  /// Return false if subsequent edits have invalidated the handle.
  Future<bool> restoreShelfRead(String undo);

  /// Add and remove only the named categories for each selected book.
  Future<void> changeShelfCategories(
    List<int> bookIds,
    List<int> added,
    List<int> removed, {
    required String revision,
  });

  /// Clear favorite and membership flags, retaining books and chapter data.
  Future<void> unfileShelf(List<int> bookIds, {required String revision});
}

/// A mixed value means keep the books' different memberships unchanged.
/// Cycling back to the initial state removes the pending edit.
final class ShelfCategoryEdits {
  ShelfCategoryEdits(Set<int> selected, Map<int, int> memberships)
    : _ids = List.unmodifiable(selected) {
    for (final entry in memberships.entries) {
      final n = entry.value;
      _initial[entry.key] = n == 0
          ? false
          : n == selected.length
          ? true
          : null;
    }
  }
  final List<int> _ids;
  final _initial = <int, bool?>{};
  final _changes = <int, bool>{};

  bool? value(int id) => _changes[id] ?? _initial[id];
  bool get changed => _ids.isNotEmpty && _changes.isNotEmpty;

  void toggle(int id) {
    if (!_initial.containsKey(id)) return;
    final next = switch (value(id)) {
      null => true,
      true => false,
      false => _initial[id] == null ? null : true,
    };
    if (next == null || next == _initial[id]) {
      _changes.remove(id);
    } else {
      _changes[id] = next;
    }
  }

  Future<void> apply(
    ShelfMutations repository, {
    required String revision,
  }) async {
    if (!changed) return;
    List<int> categories(bool include) => [
      for (final entry in _changes.entries)
        if (entry.value == include) entry.key,
    ];
    await repository.changeShelfCategories(
      _ids,
      categories(true),
      categories(false),
      revision: revision,
    );
  }
}

/// Organization is independent of favorite flags, category membership and progress.
abstract interface class BookOrganizer {
  Future<({bool archived, bool pinned})> bookOrganization(int bookId);

  Future<void> organizeBooks(
    List<int> bookIds, {
    bool? archived,
    bool? pinned,
  });
}
