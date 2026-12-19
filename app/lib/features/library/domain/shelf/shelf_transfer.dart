import '../../../downloads/domain/downloads.dart';

enum TransferKind { all, unread, refresh }

typedef TransferReport = ({int amount, int failed, bool stopped});

/// The engine chooses chapters and commits each download batch atomically.
/// Refresh keeps its per-book authorization, cancellation and verification.
final class ShelfTransfer {
  const ShelfTransfer({
    required this.linkedIds,
    required this.download,
    required this.refresh,
  });

  static const _batchSize = 128;
  final Future<List<int>> Function() linkedIds;
  final Future<DownloadTotals> Function(List<int>, {required bool unreadOnly})
  download;
  final Future<int> Function(int, bool Function()) refresh;

  Future<TransferReport> run(
    Iterable<int> ids,
    TransferKind kind, {
    required bool Function() cancelled,
  }) async {
    var amount = 0, failed = 0;
    if (kind == TransferKind.refresh) {
      final linked = (await linkedIds()).toSet();
      for (final id in ids.where(linked.contains)) {
        if (cancelled()) break;
        try {
          amount += await refresh(id, cancelled);
        } catch (_) {
          failed++;
        }
      }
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
