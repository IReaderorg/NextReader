import 'dart:typed_data';

typedef Chapter = ({String title, String text});
typedef ChapterInfo = ({String title, bool bookmarked});

class Book {
  const Book({
    required this.id,
    required this.title,
    required this.author,
    required this.count,
    this.chapter = 0,
    this.progress = 0,
    this.lastRead = 0,
    this.hasCover = false,
    this.favorite = false,
  });
  final int id;
  final String title;
  final String author;
  final int count;
  final int chapter;
  final double progress;
  final double lastRead;
  final bool hasCover;
  final bool favorite;

  double get fraction => count == 0 ? 0 : (chapter + progress) / count;
  bool get started => lastRead > 0;
  bool get finished => fraction >= 1;
}

abstract interface class LibraryRepository {
  Future<List<Book>> books();
  Future<Book?> importBook();
  Future<Book> saveBook(String title, String author, List<Chapter> chapters);
  Future<Uint8List?> cover(int id);
  Future<List<ChapterInfo>> contents(int id);
  Future<Chapter> read(int id, int chapter);
  Future<void> position(int id, int chapter, double progress);
  Future<void> bookmark(int id, int chapter, bool value);
  Future<void> favorite(int id, bool value);
  Future<void> remove(int id);
  Future<bool> export(Book book);
}

enum ShelfFilter { all, reading, unread, finished, favorites }

enum Order { recent, title, author, progress }

/// Shared by the library and reading history.
class SelectBooks {
  const SelectBooks();

  List<Book> call(
    Iterable<Book> books, {
    String query = '',
    ShelfFilter filter = ShelfFilter.all,
    Order order = Order.recent,
  }) {
    final term = query.trim().toLowerCase();
    final result = books.where((book) {
      final included = switch (filter) {
        ShelfFilter.all => true,
        ShelfFilter.reading => book.started && !book.finished,
        ShelfFilter.unread => !book.started,
        ShelfFilter.finished => book.finished,
        ShelfFilter.favorites => book.favorite,
      };
      return included &&
          (term.isEmpty ||
              book.title.toLowerCase().contains(term) ||
              book.author.toLowerCase().contains(term));
    }).toList();
    result.sort((a, b) {
      final compare = switch (order) {
        Order.recent => b.lastRead.compareTo(a.lastRead),
        Order.title => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        Order.author => a.author.toLowerCase().compareTo(
          b.author.toLowerCase(),
        ),
        Order.progress => b.fraction.compareTo(a.fraction),
      };
      return compare != 0 ? compare : b.id.compareTo(a.id);
    });
    return result;
  }
}
