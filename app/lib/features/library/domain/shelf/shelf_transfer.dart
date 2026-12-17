import '../library.dart';

enum TransferKind { all, unread, refresh }

typedef TransferReport = ({int amount, int failed, bool stopped});

/// Serial calls keep at most one chapter index in memory. The download queue
/// owns background work and rechecks source links before reading any URL.
final class ShelfTransfer {
  const ShelfTransfer({
    required this.linkedIds,
    required this.contents,
    required this.download,
    required this.refresh,
  });
  final Future<List<int>> Function() linkedIds;
  final Future<List<ChapterInfo>> Function(int) contents;
  final Future<void> Function(Book, Iterable<int>) download;
  final Future<int> Function(int, bool Function()) refresh;
  Future<TransferReport> run(
    Iterable<Book> books,
    TransferKind kind, {
    required bool Function() cancelled,
  }) async {
    final linked = (await linkedIds()).toSet();
    var amount = 0, failed = 0;
    for (final book in books) {
      if (cancelled()) break;
      if (!linked.contains(book.id)) continue;
      try {
        if (kind == TransferKind.refresh) {
          amount += await refresh(book.id, cancelled);
        } else {
          final chapters = await contents(book.id);
          if (cancelled()) break;
          final missing = [
            for (final (index, chapter) in chapters.indexed)
              if (!chapter.available &&
                  (kind == TransferKind.all || !chapter.wasRead))
                index,
          ];
          if (missing.isEmpty) continue;
          await download(book, missing);
          amount += missing.length;
        }
      } catch (_) {
        failed++;
      }
    }
    return (amount: amount, failed: failed, stopped: cancelled());
  }
}
