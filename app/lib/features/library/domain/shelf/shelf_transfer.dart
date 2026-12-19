import '../../../downloads/domain/downloads.dart';
import '../../../downloads/domain/linked_library.dart';

enum TransferKind { all, unread, refresh }

typedef TransferReport = ({int amount, int failed, bool stopped});

/// The engine chooses chapters and commits each download batch atomically.
/// Refresh keeps its per-book authorization, cancellation and verification.
final class ShelfTransfer {
  const ShelfTransfer({required this.download, required this.refresh});

  static const _batchSize = 128;
  final Future<DownloadTotals> Function(List<int>, {required bool unreadOnly})
  download;
  final Future<RefreshReport> Function({
    required Iterable<int> bookIds,
    required bool Function() cancelled,
  })
  refresh;

  Future<TransferReport> run(
    Iterable<int> ids,
    TransferKind kind, {
    required bool Function() cancelled,
  }) async {
    var amount = 0, failed = 0;
    if (kind == TransferKind.refresh) {
      final report = await refresh(bookIds: ids, cancelled: cancelled);
      amount = report.added;
      failed = report.failed;
    } else {
      final selected = ids.toList(growable: false);
      for (var start = 0; start < selected.length; start += _batchSize) {
        if (cancelled()) break;
        final result = await download(
          selected.sublist(
            start,
            (start + _batchSize).clamp(0, selected.length),
          ),
          unreadOnly: kind == TransferKind.unread,
        );
        amount += result.selected;
        failed += result.failed;
      }
    }
    return (amount: amount, failed: failed, stopped: cancelled());
  }
}
