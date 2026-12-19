import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/preview.dart';

import 'fixtures.dart';

PreviewLibrary searchFixture() => PreviewLibrary.fromBooks([
  for (var i = 0; i < 1000; i++)
    Book(
      id: i + 1,
      title: searchVolume(i),
      author: 'Author ${i % 20}',
      count: 10 + i % 90,
      chapter: i % 5,
      progress: (i % 100) / 100,
      lastRead: (i + 1) * 1000.0,
      downloaded: i.isEven ? 5 : 0,
      favorite: i % 3 == 0,
    ),
]);

Future<ShelfSnapshot> search(PreviewLibrary library) => library.queryShelf(
  ShelfView(
    order: ShelfOrder.lastRead,
    ascending: false,
    filters: const {ShelfRule.started: true, ShelfRule.downloaded: true},
  ),
  search: '050',
);

/// Counts calls made by the real shelf. The repository and ordering are
/// the existing preview, so these numbers measure Flutter work only.
final class RenderShelf extends PreviewLibrary {
  RenderShelf(int books)
    : super.fromBooks([
        for (var i = 0; i < books; i++)
          Book(
            id: i + 1,
            title: shelfVolume(i),
            author: 'Author ${i % 15}',
            count: 25,
            chapter: i % 25,
            progress: 0.4,
            lastRead: (1000000 - i).toDouble(),
          ),
      ]);

  int queries = 0, pages = 0, largestFetch = 0, lastCount = 0;

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async {
    queries++;
    final result = await super.queryShelf(view, search: search, limit: limit);
    lastCount = result.ids.length;
    if (result.items.length > largestFetch) largestFetch = result.items.length;
    return result;
  }

  @override
  Future<List<Book>> shelfPage(List<int> ids) {
    pages++;
    if (ids.length > largestFetch) largestFetch = ids.length;
    return super.shelfPage(ids);
  }
}
