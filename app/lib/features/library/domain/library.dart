import 'dart:typed_data';

import 'chapter_health.dart';
import 'notebook.dart';

typedef Chapter = ({String title, String text});
typedef ChapterInfo = ({
  String title,
  bool bookmarked,
  bool available,
  bool wasRead,
});

enum BackupNoticeKind {
  unmatchedHistory,
  missingOfflineText,
  booksWithoutChapters,
  skippedPages,
  numericHistory,
  unsupportedFields,
  excludedTrackers,
  excludedThemes,
  excludedStatistics,
  excludedSettings,
  pendingBooks,
  collections,
  annotations,
  keepGoals,
  importGoals,
  readingSessions,
  categoryRules,
}

typedef BackupNotice = ({BackupNoticeKind kind, int count});

typedef BackupReport = ({
  int added,
  int duplicates,
  int unavailable,
  int quotes,
  int reviews,
  int translations,
  List<BackupNotice> warnings,
});

class Collection {
  const Collection(this.id, this.name);
  final int id;
  final String name;
  static const all = Collection(0, 'All');
}

abstract interface class BackupRepository {
  Future<bool> backup();
  Future<BackupReport?> restore(Future<bool> Function(BackupReport) approve);
}

abstract interface class RestorableBackupArchive {
  Future<Uint8List> backupBytes();
  Future<BackupReport?> restoreBytes(
    String name,
    List<int> bytes,
    Future<bool> Function(BackupReport) approve,
  );
}

abstract interface class CollectionRepository {
  Future<List<Collection>> collections();
  Future<Set<int>> members(int category);
  Future<Set<int>> bookCollections(int id);
  Future<int> createCollection(String name, {int? bookId});
  Future<void> assign(int category, int id, bool value);
  Future<void> deleteCollection(int category);
}

typedef ChapterActivity = ({
  int bookId,
  int index,
  String title,
  double time,
  bool available,
  bool wasRead,
});

abstract interface class ActivityRepository {
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
  });
  Future<void> clearHistory({int? id});
  Future<void> markRead(int id, int index, bool value);
}

class Book {
  const Book({
    required this.id,
    required this.title,
    required this.author,
    required this.count,
    this.unread,
    this.downloaded,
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
  final int? unread;
  final int? downloaded;
  final int chapter;
  final double progress;
  final double lastRead;
  final bool hasCover;
  final bool favorite;

  double get fraction => count == 0 ? 0 : (chapter + progress) / count;
  bool get started => lastRead > 0;
  bool get finished => fraction >= 1;
}

abstract interface class LibraryRepository
    implements
        CollectionRepository,
        BackupRepository,
        ActivityRepository,
        Notebook {
  Future<List<Book>> books();
  Future<Book?> importBook();
  Future<Book> saveBook(String title, String author, List<Chapter> chapters);
  Future<Uint8List?> cover(int id);
  Future<List<ChapterInfo>> contents(int id);
  Future<Chapter> read(int id, int chapter);

  /// Inspect downloaded chapters without fetching missing text. Progress
  /// counts only available chapters. Callers discard cancelled results.
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  });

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
