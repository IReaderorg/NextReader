import 'dart:async';

import '../../library/domain/chapter_health.dart';

enum DownloadState { queued, paused, failed }

enum DownloadAction { pause, resume, cancel, retryFailed }

enum DownloadFailure {
  unavailable,
  changed,
  network,
  content,
  verification,
  storage,
}

enum DownloadIssue {
  storage,
  invalid,
  limit,
  paused,
  unavailable,
  busy,
  verification,
  stale,
}

final class DownloadException implements Exception {
  const DownloadException(this.issue);
  final DownloadIssue issue;
}

/// A queue row carries progress only. The book picker can ask separately for
/// pending ordinals without fetching source URLs, content or job identities.
final class DownloadJob {
  const DownloadJob({
    required this.bookId,
    required this.title,
    required this.total,
    required this.completed,
    required this.state,
    this.failure,
  });
  final int bookId;
  final String title;
  final int total;
  final int completed;
  final DownloadState state;
  final DownloadFailure? failure;
}

/// A one-book verification can only be requested by a deliberate resume.
/// Its adapter owns the opaque request and verifies it against the current job.
final class DownloadVerification {
  const DownloadVerification(this.bookId, this.resume);
  final int bookId;
  final Future<DownloadSnapshot> Function() resume;
}

final class DownloadSnapshot {
  const DownloadSnapshot({
    required this.revision,
    this.jobs = const [],
    this.wakeAfterMs,
    this.verification,
  });
  final int revision;
  final List<DownloadJob> jobs;
  final int? wakeAfterMs;
  final DownloadVerification? verification;
}

/// Selected chapters include work already pending. Failures count linked
/// books that did not fit in the queue, not individual chapters.
typedef DownloadSelection = ({
  DownloadSnapshot queue,
  int selected,
  int failed,
});
typedef DownloadTotals = ({int selected, int failed});

abstract interface class DownloadPacing {
  Future<int> delay();
  Future<void> setDelay({required int expected, required int milliseconds});
}

/// One on-demand snapshot. Queue admission remains authoritative.
abstract interface class PendingDownloadIndex {
  Future<Set<int>> pendingChapters(int bookId);
}

abstract interface class DownloadStore {
  Future<DownloadSnapshot> load();
  Future<DownloadSnapshot?> poll(int revision);
  Future<DownloadSnapshot> add(int bookId, List<int> chapters);
  Future<DownloadSnapshot> repair(
    int bookId,
    List<ChapterHealthRepair> chapters,
  );
  Future<DownloadSelection> addBooks(
    List<int> bookIds, {
    required bool unreadOnly,
  });
  Future<DownloadSnapshot> exclude(int bookId, List<int> chapters);
  Future<DownloadSnapshot> control(DownloadAction operation, {int? bookId});
  Future<DownloadSnapshot> work();
}

/// A projection shared by the book and queue screens. The engine schedules
/// transfers independently, so closing a screen stops only progress polling.
final class DownloadQueue {
  DownloadQueue(this._store);

  final DownloadStore _store;
  DownloadPacing? get pacing => switch (_store) {
    final DownloadPacing value => value,
    _ => null,
  };
  PendingDownloadIndex? get pending => switch (_store) {
    final PendingDownloadIndex value => value,
    _ => null,
  };
  late final _events = StreamController<void>.broadcast(
    onListen: _schedule,
    onCancel: _stop,
  );
  Stream<void> get changes => _events.stream;
  DownloadSnapshot _snapshot = const DownloadSnapshot(revision: -1);
  List<DownloadJob> get jobs => _snapshot.jobs;
  DownloadIssue? _issue;
  DownloadIssue? get issue => _issue;
  Timer? _timer;
  bool _disposed = false;
  bool _polling = false;
  bool _verifying = false;

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _schedule() {
    _stop();
    final ms = _snapshot.wakeAfterMs;
    if (_disposed ||
        _polling ||
        _issue != null ||
        ms == null ||
        !_events.hasListener) {
      return;
    }
    _timer = Timer(Duration(milliseconds: ms.clamp(100, 30000)), _poll);
  }

  Future<void> _poll() async {
    final revision = _snapshot.revision;
    _polling = true;
    try {
      final next = await _store.poll(revision);
      if (next != null) _accept(next);
    } on DownloadException catch (error) {
      _failed(revision, error.issue);
    } finally {
      _polling = false;
      _schedule();
    }
  }

  void _failed(int revision, DownloadIssue issue) {
    if (_disposed || revision != _snapshot.revision) return;
    _issue = issue;
    _stop();
    _events.add(null);
  }

  void _accept(DownloadSnapshot next) {
    if (_disposed || next.revision < _snapshot.revision) return;
    _snapshot = next;
    _issue = null;
    _events.add(null);
    _schedule();
  }

  void _observe(DownloadSnapshot next) {
    // A passive screen refresh cannot repair an interrupted worker start.
    // Keep the retry action available until progress or an explicit retry.
    if (_issue != null &&
        next.revision == _snapshot.revision &&
        next.wakeAfterMs != null) {
      return;
    }
    _accept(next);
  }

  Future<void> load() async => _observe(await _store.load());

  Future<void> retry() => _apply(_store.load(), start: true);

  Future<void> _apply(
    FutureOr<DownloadSnapshot> command, {
    bool start = false,
  }) async {
    final next = await command;
    _accept(next);
    // Once the engine accepts a start request it must be nudged even if a
    // newer snapshot won the UI race or the caller already closed the page.
    // The worker checks the current queue before starting any transfer.
    if (!start || next.wakeAfterMs == null) return;
    try {
      _accept(await _store.work());
    } on DownloadException catch (error) {
      _failed(next.revision, error.issue);
      rethrow;
    }
  }

  Future<void> add(int bookId, List<int> chapters) =>
      _apply(_store.add(bookId, chapters), start: true);

  Future<void> repair(int bookId, List<ChapterHealthRepair> chapters) =>
      _apply(_store.repair(bookId, chapters), start: true);

  Future<DownloadTotals> addBooks(
    List<int> bookIds, {
    required bool unreadOnly,
  }) async {
    final result = await _store.addBooks(bookIds, unreadOnly: unreadOnly);
    if (result.selected > 0) {
      await _apply(result.queue, start: true);
    } else {
      _observe(result.queue);
    }
    return (selected: result.selected, failed: result.failed);
  }

  Future<void> exclude(int bookId, Set<int> chapters) =>
      _apply(_store.exclude(bookId, chapters.toList()));

  Future<void> pause(int bookId) =>
      _apply(_store.control(DownloadAction.pause, bookId: bookId));

  Future<void> resume(int bookId) async {
    final verification = _snapshot.verification;
    if (verification == null || verification.bookId != bookId) {
      return _apply(
        _store.control(DownloadAction.resume, bookId: bookId),
        start: true,
      );
    }
    if (_verifying) throw const DownloadException(DownloadIssue.busy);
    _verifying = true;
    try {
      await _apply(verification.resume(), start: true);
    } finally {
      _verifying = false;
    }
  }

  Future<void> cancel(int bookId) =>
      _apply(_store.control(DownloadAction.cancel, bookId: bookId));

  Future<void> pauseAll() => _apply(_store.control(DownloadAction.pause));
  Future<void> resumeAll() =>
      _apply(_store.control(DownloadAction.resume), start: true);
  Future<void> retryFailed() =>
      _apply(_store.control(DownloadAction.retryFailed), start: true);
  Future<void> clearAll() => _apply(_store.control(DownloadAction.cancel));

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _stop();
    _snapshot = const DownloadSnapshot(revision: -1);
    unawaited(_events.close());
  }
}
