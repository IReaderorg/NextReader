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

/// The revision belongs to the reviewed books, memberships and operation.
typedef ShelfFilingReview = ({
  Map<Collection, int> memberships,
  String revision,
});

/// Exact, whole byline in the same archive scope. The originating book
/// is excluded. An older host can decline this request without broadening it.
abstract interface class ShelfAuthorQueries {
  Future<ShelfSnapshot?> booksByAuthor(Book original, {int limit = 64});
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

  /// Category editing needs all labels. Removal reviews only affected groups.
  Future<ShelfFilingReview> reviewShelfFiling(
    List<int> ids, {
    bool unfile = false,
  });
}

final class StaleShelf implements Exception {
  const StaleShelf([this.cause]);
  final Object? cause;
}
