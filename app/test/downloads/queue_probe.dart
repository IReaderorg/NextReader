import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';

/// Scripted bridge replies. The real Rust tests own chapter selection,
/// checkpointing, retries, and cancellation while a transfer is in flight.
class QueueProbe implements DownloadStore {
  DownloadSnapshot response = const DownloadSnapshot(revision: 0);
  final repairs = <(int, List<ChapterHealthRepair>)>[];
  final adds = <(int, List<int>)>[];
  final selections = <(List<int>, bool)>[];
  final excludes = <(int, List<int>)>[];
  final actions = <(DownloadAction, int?)>[];
  final polls = <int>[];
  int starts = 0;
  Future<DownloadSnapshot?> Function()? onPoll;
  Future<DownloadSnapshot> Function()? onRepair;
  Future<DownloadSnapshot> Function()? onAdd;
  Future<DownloadSelection> Function()? onAddBooks;
  Future<DownloadSnapshot> Function()? onWork;
  Future<DownloadSnapshot> Function(DownloadAction operation, int? bookId)?
  onControl;

  @override
  Future<DownloadSnapshot> load() async => response;

  @override
  Future<DownloadSnapshot?> poll(int revision) async {
    polls.add(revision);
    return onPoll?.call();
  }

  @override
  Future<DownloadSnapshot> add(int bookId, List<int> chapters) async {
    adds.add((bookId, chapters));
    return onAdd == null ? response : await onAdd!();
  }

  @override
  Future<DownloadSnapshot> repair(
    int bookId,
    List<ChapterHealthRepair> chapters,
  ) async {
    repairs.add((bookId, chapters));
    return onRepair == null ? response : await onRepair!();
  }

  @override
  Future<DownloadSelection> addBooks(
    List<int> bookIds, {
    required bool unreadOnly,
  }) async {
    selections.add((bookIds, unreadOnly));
    return onAddBooks == null
        ? (queue: response, selected: 0, failed: 0)
        : await onAddBooks!();
  }

  @override
  Future<DownloadSnapshot> exclude(int bookId, List<int> chapters) async {
    excludes.add((bookId, chapters));
    return response;
  }

  @override
  Future<DownloadSnapshot> control(
    DownloadAction operation, {
    int? bookId,
  }) async {
    actions.add((operation, bookId));
    return onControl == null ? response : await onControl!(operation, bookId);
  }

  @override
  Future<DownloadSnapshot> work() async {
    starts++;
    return onWork == null ? response : await onWork!();
  }
}

const paused = DownloadJob(
  bookId: 2,
  title: 'Tide',
  total: 3,
  completed: 1,
  state: DownloadState.paused,
);
const active = DownloadJob(
  bookId: 2,
  title: 'Tide',
  total: 3,
  completed: 1,
  state: DownloadState.queued,
);
const failed = DownloadJob(
  bookId: 3,
  title: 'Garden',
  total: 6,
  completed: 4,
  state: DownloadState.failed,
  failure: DownloadFailure.network,
);
