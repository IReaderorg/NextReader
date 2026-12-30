import 'dart:async';

import '../../library/domain/chapter_health.dart';
import '../../library/domain/library.dart' show ReviewedUpdate;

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
    this.lastChapterBytesPerSecond,
  });
  final int bookId;
  final String title;
  final int total;
  final int completed;
  final DownloadState state;
  final DownloadFailure? failure;
  final int? lastChapterBytesPerSecond;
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

/// Atomic chapter operations. A submitted review must never be downgraded
/// to an ordinal-only write if its host is unavailable or rejects the rows.
abstract interface class ReviewedChapterDownloads implements DownloadStore {
  Future<DownloadSnapshot> queueReviewedUpdates(List<ReviewedUpdate> entries);
  Future<String> reviewDownloadEviction(
    int bookId,
    List<int> chapters,
    String readRevision,
  );
  Future<DownloadSnapshot> evictReviewedDownloads(
    int bookId,
    List<int> chapters,
    String review,
  );
}

/// A null poll guarantees an empty queue at this revision is still empty,
/// even while no worker is running.
abstract interface class IdleDownloadPolling implements DownloadStore {}

/// A pre-review server can report unsupported by returning null. A failed
/// review or checked write must never fall back to a book ID alone.
abstract interface class ReviewedDownloadStore implements DownloadStore {
  Future<List<String>?> reviewControls({
    required int revision,
    required List<int> bookIds,
  });
  Future<DownloadSnapshot> controlReviewed(
    DownloadAction operation, {
    required int bookId,
    required String review,
  });
  Future<DownloadSnapshot> clearReviewed({required int revision});
}

typedef DownloadControl = Future<void> Function(DownloadAction operation);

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
  int get revision => _snapshot.revision;
  List<DownloadJob> get jobs => _snapshot.jobs;
  DownloadIssue? _issue;
  DownloadIssue? get issue => _issue;
  Timer? _timer;
  bool _disposed = false;
  int _startAttempt = 0;
  int _lastStarted = 0;
  bool _polling = false;
  bool _verifying = false;
  bool _reviewed = false;

  /// Selected cancellation needs job-bound reviews. A legacy host may still
  /// handle the single-job controls without issuing review tokens.
  bool get supportsReviewedControls => _reviewed && !_disposed;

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
    final started = _lastStarted;
    _polling = true;
    try {
      final next = await _store.poll(revision);
      if (next != null) _observe(next);
    } on DownloadException catch (error) {
      // Restarting the worker need not advance the durable queue revision.
      if (started == _lastStarted && _issue == null) {
        _failed(revision, error.issue);
      }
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

  // Editing a different row advances the queue clock but cannot restart a
  // worker. Only compare rows after an error, never during ordinary polling.
  static bool _stillQueued(DownloadSnapshot before, DownloadSnapshot after) {
    if (after.wakeAfterMs == null) return false;
    if (before.revision == after.revision) return true;
    final pending = {
      for (final job in before.jobs)
        if (job.state == DownloadState.queued) job.bookId: job.completed,
    };
    var unchanged = false;
    for (final job in after.jobs) {
      final completed = pending[job.bookId];
      if (completed == null || job.state != DownloadState.queued) continue;
      if (job.completed > completed) return false;
      unchanged = true;
    }
    return unchanged;
  }

  void _accept(DownloadSnapshot next, {bool keepIssue = false}) {
    if (_disposed || next.revision < _snapshot.revision) return;
    _snapshot = next;
    if (!keepIssue) _issue = null;
    _events.add(null);
    _schedule();
  }

  void _observe(DownloadSnapshot next) {
    final pending = _issue != null && _stillQueued(_snapshot, next);
    if (pending && next.revision == _snapshot.revision) return;
    _accept(next, keepIssue: pending);
  }

  Future<void> load() async => _observe(await _store.load());

  /// Details already displays the shared snapshot. Even paused jobs need a
  /// fresh read because titles and challenges can change outside the clock.
  Future<void> refreshIfChanged() async {
    if (_disposed) return;
    if (_store is! IdleDownloadPolling ||
        revision < 0 ||
        jobs.isNotEmpty ||
        _issue != null ||
        _polling ||
        _verifying ||
        _snapshot.verification != null ||
        _snapshot.wakeAfterMs != null) {
      return load();
    }
    final DownloadSnapshot? next;
    try {
      next = await _store.poll(revision);
    } on DownloadException {
      // Older hosts may still support a full read.
      if (!_disposed) await load();
      return;
    }
    if (next != null) _observe(next);
  }

  Future<void> retry() => _apply(_store.load(), start: true);

  Future<void> _apply(
    FutureOr<DownloadSnapshot> command, {
    bool start = false,
    bool legacyControl = false,
  }) async {
    final next = await command;
    _observe(next);
    // Once the engine accepts a start request it must be nudged even if a
    // newer snapshot won the UI race or the caller already closed the page.
    // The worker checks the current queue before starting any transfer.
    if (!start || next.wakeAfterMs == null) {
      if (legacyControl) _requireRevision(next.revision);
      return;
    }
    final attempt = ++_startAttempt;
    final bool overtaken;
    try {
      final started = await _store.work();
      // A batch of ID-only controls cannot adopt an intervening snapshot as
      // its own. Still publish worker progress before retiring the batch.
      overtaken =
          legacyControl &&
          (revision != next.revision || started.revision < revision);
      if (attempt == _startAttempt) {
        _lastStarted = attempt;
        // A later cancellation can overtake a successful restart. Keep that
        // newer snapshot and resume polling for the remaining queued work.
        if (started.revision < revision &&
            _issue != null &&
            _stillQueued(started, _snapshot)) {
          _accept(_snapshot);
        } else {
          _accept(started);
        }
      } else {
        _observe(started);
      }
    } on DownloadException catch (error) {
      if (attempt == _startAttempt && _stillQueued(next, _snapshot)) {
        _failed(_snapshot.revision, error.issue);
      }
      rethrow;
    }
    if (overtaken) throw const DownloadException(DownloadIssue.stale);
  }

  Future<void> add(int bookId, List<int> chapters) =>
      _apply(_store.add(bookId, chapters), start: true);

  bool get reviewsChapters => _store is ReviewedChapterDownloads;

  Future<void> addReviewedUpdates(List<ReviewedUpdate> entries) async {
    final store = _store;
    if (_disposed) throw const DownloadException(DownloadIssue.stale);
    if (store is! ReviewedChapterDownloads) {
      throw const DownloadException(DownloadIssue.unavailable);
    }
    await _apply(
      store.queueReviewedUpdates(List<ReviewedUpdate>.unmodifiable(entries)),
      start: true,
    );
  }

  Future<Future<void> Function()> reviewEviction(
    int bookId,
    Set<int> indices,
    String? readRevision,
  ) async {
    final store = _store;
    if (_disposed) throw const DownloadException(DownloadIssue.stale);
    if (store is! ReviewedChapterDownloads ||
        readRevision == null ||
        readRevision.isEmpty) {
      throw const DownloadException(DownloadIssue.unavailable);
    }
    final chapters = List<int>.unmodifiable(indices);
    final token = await store.reviewDownloadEviction(
      bookId,
      chapters,
      readRevision,
    );
    if (_disposed || token.isEmpty) {
      throw const DownloadException(DownloadIssue.stale);
    }
    return () {
      if (_disposed) throw const DownloadException(DownloadIssue.stale);
      return _apply(store.evictReviewedDownloads(bookId, chapters, token));
    };
  }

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
    await _verify(verification);
  }

  Future<void> _verify(DownloadVerification verification) async {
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

  /// A notification represents just the rows in its displayed phase. Never
  /// let a delayed tap affect new jobs, failures or another paused selection.
  Future<void> controlNotice({
    required int revision,
    required DownloadState state,
    required DownloadAction action,
    required bool Function() current,
  }) async {
    if (state == DownloadState.failed ||
        action == DownloadAction.retryFailed ||
        (action == DownloadAction.pause && state != DownloadState.queued) ||
        (action == DownloadAction.resume && state != DownloadState.paused)) {
      throw const DownloadException(DownloadIssue.invalid);
    }
    _requireRevision(revision);
    final targets = [
      for (final job in jobs)
        if (job.state == state) job.bookId,
    ];
    if (!current() || targets.isEmpty) {
      throw const DownloadException(DownloadIssue.stale);
    }
    final reviewed = await reviewControls(revision: revision, bookIds: targets);
    if (!supportsReviewedControls) {
      throw const DownloadException(DownloadIssue.stale);
    }
    for (final command in reviewed.values) {
      if (!current()) throw const DownloadException(DownloadIssue.stale);
      await command(action);
    }
  }

  void _requireRevision(int expected) {
    if (_disposed || expected < 0 || expected != revision) {
      throw const DownloadException(DownloadIssue.stale);
    }
  }

  Future<List<String>?> _tokens(int expected, List<int> ids) async {
    _requireRevision(expected);
    final store = _store;
    if (store is! ReviewedDownloadStore) return null;
    final tokens = await store.reviewControls(revision: expected, bookIds: ids);
    if (_disposed || (tokens == null && _reviewed)) {
      throw const DownloadException(DownloadIssue.stale);
    }
    if (tokens == null) return null;
    _reviewed = true;
    if (tokens.length != ids.length || tokens.any((token) => token.isEmpty)) {
      throw const DownloadException(DownloadIssue.stale);
    }
    return tokens;
  }

  /// Bind each opaque review to its own job. The UI can retain these actions
  /// while the worker advances progress or another reviewed job is changed.
  Future<Map<int, DownloadControl>> reviewControls({
    required int revision,
    required List<int> bookIds,
    bool verification = false,
  }) async {
    _requireRevision(revision);
    if (bookIds.isEmpty ||
        bookIds.length > 1024 ||
        bookIds.any((id) => id <= 0 || id > 0xffffffff) ||
        bookIds.toSet().length != bookIds.length) {
      throw const DownloadException(DownloadIssue.invalid);
    }
    if (verification) {
      final challenge = _snapshot.verification;
      if (challenge == null ||
          bookIds.length != 1 ||
          challenge.bookId != bookIds.single) {
        throw const DownloadException(DownloadIssue.verification);
      }
      return {
        challenge.bookId: (action) {
          if (_disposed || action != DownloadAction.resume) {
            throw const DownloadException(DownloadIssue.stale);
          }
          return _verify(challenge);
        },
      };
    }
    final ids = List<int>.unmodifiable(bookIds);
    final tokens = await _tokens(revision, ids);
    return {
      for (var i = 0; i < ids.length; i++)
        ids[i]: _controlFor(ids[i], tokens?[i]),
    };
  }

  DownloadControl _controlFor(int id, String? token) => (operation) {
    if (_disposed || (token == null && _reviewed)) {
      throw const DownloadException(DownloadIssue.stale);
    }
    if (operation == DownloadAction.retryFailed) {
      throw const DownloadException(DownloadIssue.invalid);
    }
    return _apply(
      token == null
          ? _store.control(operation, bookId: id)
          : (_store as ReviewedDownloadStore).controlReviewed(
              operation,
              bookId: id,
              review: token,
            ),
      start: operation == DownloadAction.resume,
      legacyControl: token == null,
    );
  };

  /// Decide support before the confirmation opens. A newer queue needs a new
  /// confirmation even when every visible field still looks identical.
  Future<Future<void> Function()> reviewClear(int expected) async {
    _requireRevision(expected);
    if (jobs.isEmpty) throw const DownloadException(DownloadIssue.stale);
    final checked =
        _reviewed || await _tokens(expected, [jobs.first.bookId]) != null;
    _requireRevision(expected);
    return () {
      _requireRevision(expected);
      if (checked) {
        return _apply(
          (_store as ReviewedDownloadStore).clearReviewed(revision: expected),
        );
      }
      if (_reviewed) throw const DownloadException(DownloadIssue.stale);
      return clearAll();
    };
  }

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
