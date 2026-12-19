import '../library.dart';
import 'shelf_view.dart';

/// Categories have positive IDs. Built-ins keep their stable nonpositive IDs
/// and use localized labels at render time.
final class ShelfTab {
  const ShelfTab({required this.id, required this.name, required this.count});

  final int id;
  final String name;
  final int count;
}

/// An ordered ID snapshot keeps selection and deferred pages on the same
/// result set, even if the library acquires new books while scrolling.
final class ShelfSnapshot {
  const ShelfSnapshot({
    required this.category,
    required this.libraryCount,
    required this.tabs,
    required this.ids,
    required this.items,
    this.resume,
  });

  final int category;
  final int libraryCount;
  final List<ShelfTab> tabs;
  final List<int> ids;
  final List<Book> items;
  final Book? resume;
}

abstract interface class ShelfQueries {
  /// A null search uses the chosen tab. An empty search still searches the
  /// entire library with the active filters and ordering.
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  });

  /// Resolve up to 128 IDs in order. If a book has disappeared, refresh the
  /// snapshot before applying a selection or showing more pages.
  Future<List<Book>> shelfPage(List<int> ids);

  Future<Book?> randomBook();

  /// Include every category, even when none of the selected books belong to it.
  Future<Map<Collection, int>> selectionCategories(List<int> ids);
}

final class StaleShelf implements Exception {
  const StaleShelf([this.cause]);
  final Object? cause;
}
