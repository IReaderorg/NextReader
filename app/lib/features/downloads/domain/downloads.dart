import 'dart:async';

import '../../sources/domain/source.dart';

enum DownloadState { queued, paused, failed }

class DownloadJob {
  DownloadJob({
    required this.bookId,
    required this.title,
    required List<int> chapters,
    this.completed = 0,
    this.state = DownloadState.queued,
    this.failure,
  }) : chapters = List.unmodifiable(chapters) {
    if (bookId <= 0 ||
        chapters.isEmpty ||
        chapters.length > 10000 ||
        chapters.any((i) => i < 0 || i >= 10000) ||
        completed < 0 ||
        completed >= chapters.length) {
      throw const FormatException('Invalid download selection.');
    }
  }
  final int bookId;
  final String title;
  final List<int> chapters;
  final int completed;
  final DownloadState state;
  final String? failure;
  int get next => chapters[completed];
  DownloadJob._(DownloadJob from, this.completed, this.state, this.failure)
    : bookId = from.bookId,
      title = from.title,
      chapters = from.chapters;
  DownloadJob status(DownloadState state, [String? error]) =>
      DownloadJob._(this, completed, state, error);
  DownloadJob? advance() => completed + 1 == chapters.length
      ? null
      : DownloadJob._(this, completed + 1, state, null);
}

abstract interface class QueueStore {
  Future<List<DownloadJob>> load();
  Future<void> save(List<DownloadJob> items);
}

typedef FetchChapter = Future<void> Function(
  int bookId,
  int index,
  bool Function() active,
);

/// The network worker never holds the write queue. Pause, revocation and
/// cancellation can overtake a request, which checks its job before committing.
class DownloadQueue {
  DownloadQueue(this.store, this.fetch);
  final QueueStore store;
  final FetchChapter fetch;
  final _events = StreamController<void>.broadcast();
  Stream<void> get changes => _events.stream;
  List<DownloadJob> _jobs = const [];
  List<DownloadJob> get jobs => _jobs;
  Future<void>? _initializing;
  Future<void> _writes = Future.value();
  Future<void>? _worker;
  bool _disposed = false;
  bool storageFailed = false;

  Future<void> load() => _initializing ??= _load();
  Future<void> _load() async {
    try {
      final prior = await store.load();
      if (_disposed) return;
      // Restart never silently issues network requests.
      _jobs = List.unmodifiable(
        prior.map(
          (job) => job.state == DownloadState.queued
              ? job.status(DownloadState.paused)
              : job,
        ),
      );
      _events.add(null);
    } catch (_) {
      _initializing = null;
      rethrow;
    }
  }

  Future<void> add(int bookId, String title, List<int> chapters) {
    final requested = chapters.toSet();
    return _edit(bookId, (prior) {
      final pending = <int>{
        if (prior != null) ...prior.chapters.skip(prior.completed),
        ...requested,
      };
      return DownloadJob(
        bookId: bookId,
        title: title,
        chapters: pending.toList(),
      );
    });
  }

  Future<void> pause(int bookId) =>
      _edit(bookId, (job) => job?.status(DownloadState.paused));
  Future<void> resume(int bookId) =>
      _edit(bookId, (job) => job?.status(DownloadState.queued));
  Future<void> cancel(int bookId) => _edit(bookId, (_) => null);

  Future<void> pauseAll() => _editAll(
    (jobs) => [
      for (final job in jobs)
        job.state == DownloadState.queued
            ? job.status(DownloadState.paused)
            : job,
    ],
  );

  Future<void> resumeAll() => _editAll(
    (jobs) => [
      for (final job in jobs)
        job.state != DownloadState.queued
            ? job.status(DownloadState.queued)
            : job,
    ],
  );

  Future<void> retryFailed() => _editAll(
    (jobs) => [
      for (final job in jobs)
        job.state == DownloadState.failed
            ? job.status(DownloadState.queued)
            : job,
    ],
  );

  Future<void> clearAll() => _editAll((_) => const []);

  Future<void> _editAll(
    List<DownloadJob> Function(List<DownloadJob>) transform,
  ) {
    final action = _writes.then((_) async {
      await load();
      if (_disposed) return;
      final updated = List<DownloadJob>.unmodifiable(transform(_jobs));
      await store.save(updated);
      if (_disposed) return;
      _jobs = updated;
      storageFailed = false;
      _events.add(null);
      _kick();
    });
    _writes = action.catchError((Object _) {});
    return action;
  }

  Future<void> exclude(int bookId, Set<int> chapters) => _edit(bookId, (job) {
    if (job == null) return null;
    final pending = job.chapters.skip(job.completed);
    final kept = pending.where((i) => !chapters.contains(i)).toList();
    if (kept.length == job.chapters.length - job.completed) return job;
    if (kept.isEmpty) return null;
    return DownloadJob(
      bookId: bookId,
      title: job.title,
      chapters: kept,
      state: job.state,
      failure: job.failure,
    );
  });

  Future<void> _edit(int id, DownloadJob? Function(DownloadJob?) change) {
    final action = _writes.then((_) async {
      await load();
      if (_disposed) return;
      final prior = _jobs.where((e) => e.bookId == id).firstOrNull;
      final next = change(prior);
      if (identical(prior, next)) return;
      final updated = List<DownloadJob>.unmodifiable([
        for (final item in _jobs)
          if (item.bookId != id) item else ?next,
        if (prior == null && next != null) next,
      ]);
      await store.save(updated);
      if (_disposed) return;
      _jobs = updated;
      storageFailed = false;
      _events.add(null);
      _kick();
    });
    _writes = action.catchError((Object _) {});
    return action;
  }

  DownloadJob? get _next =>
      _jobs.where((e) => e.state == DownloadState.queued).firstOrNull;
  void _kick() {
    if (_disposed || storageFailed || _next == null || _worker != null) return;
    _worker = _drain().whenComplete(() {
      _worker = null;
      _kick();
    });
  }

  Future<void> _drain() async {
    while (!_disposed) {
      final current = _next;
      if (current == null) return;
      bool active() => !_disposed && _jobs.contains(current);
      String? failure;
      try {
        await fetch(current.bookId, current.next, active);
      } catch (error) {
        failure = error is SourceFailure
            ? error.message
            : 'Chapter download failed.';
      }
      if (!active()) continue;
      try {
        await _edit(current.bookId, (job) {
          if (!identical(job, current)) return job;
          return failure == null
              ? current.advance()
              : current.status(DownloadState.failed, failure);
        });
      } catch (_) {
        storageFailed = true;
        if (!_disposed) _events.add(null);
        return;
      }
    }
  }

  Future<void> idle() async {
    await _writes;
    while (_worker != null) {
      await _worker;
    }
  }

  void dispose() {
    _disposed = true;
    unawaited(_events.close());
  }
}
