import '../library.dart';

enum TransferKind { all, unread, refresh }

typedef TransferReport = ({int amount, int failed, bool stopped});

/// Serial calls keep at most one chapter index in memory. The download queue
/// owns background work and rechecks source links before reading any URL.
final class ShelfTransfer {
  const ShelfTransfer({
    required this.linkedIds,
    required this.shelfPage,
    required this.contents,
    required this.download,
    required this.refresh,
  });
  final Future<List<int>> Function() linkedIds;
  final Future<List<Book>> Function(List<int>) shelfPage;
  final Future<List<ChapterInfo>> Function(int) contents;
  final Future<void> Function(Book, Iterable<int>) download;
  final Future<int> Function(int, bool Function()) refresh;
  Future<TransferReport> run(
    Iterable<int> ids,
    TransferKind kind, {
    required bool Function() cancelled,
  }) async {
    final linked = (await linkedIds()).toSet();
    var amount = 0, failed = 0;
    final selected = ids.where(linked.contains).toList();
    for (var start = 0; start < selected.length && !cancelled(); start += 128) {
      final batch = selected.sublist(
        start,
        (start + 128).clamp(0, selected.length),
      );
      if (kind == TransferKind.refresh) {
        for (final id in batch) {
          if (cancelled()) break;
          try {
            amount += await refresh(id, cancelled);
          } catch (_) {
            failed++;
          }
        }
        continue;
      }
      for (final book in await shelfPage(batch)) {
        if (cancelled()) break;
        try {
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
        } catch (_) {
          failed++;
        }
      }
    }
    return (amount: amount, failed: failed, stopped: cancelled());
  }
}
