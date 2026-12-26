part of 'downloads_page.dart';

enum _Transfer { pause, resume, retry, cancel }

// A failed job without a reported cause is distinct from "all reasons".
typedef _FailureReason = ({DownloadFailure? cause});

bool _sameJob(DownloadJob before, DownloadJob now) =>
    before.bookId == now.bookId &&
    before.title == now.title &&
    before.total == now.total &&
    before.state == now.state &&
    before.failure == now.failure &&
    (before.completed == now.completed ||
        (before.state == DownloadState.queued &&
            now.completed > before.completed));

bool _selectableJob(DownloadJob job) =>
    job.failure != DownloadFailure.verification &&
    job.failure != DownloadFailure.changed;

bool _eligible(DownloadJob job, _Transfer action) {
  if (!_selectableJob(job)) return false;
  return switch (action) {
    _Transfer.pause => job.state == DownloadState.queued,
    _Transfer.resume => job.state == DownloadState.paused,
    _Transfer.retry => job.state == DownloadState.failed,
    _Transfer.cancel => true,
  };
}

/// Only the bounded queue snapshot participates in search. Progress changes
/// reuse the same visible IDs, focus nodes, list positions and title matches.
final class _QueueView {
  final selection = ShelfSelection();
  final ids = <int>[];
  final _positions = <int, int>{};
  final _indices = <int, int>{};
  final counts = <DownloadState, int>{};
  final failures = <_FailureReason, int>{};
  int version = 0;
  int? current;
  int pause = 0, resume = 0, retry = 0;
  bool searching = false;
  String _query = '';
  String get query => _query;
  RegExp? _pattern;
  final _matches = <int, ({String title, bool matches})>{};

  set query(String value) {
    if (value == _query) return;
    _query = value;
    _matches.clear();
    _pattern = value.isEmpty
        ? null
        : RegExp(RegExp.escape(value), caseSensitive: false, unicode: true);
  }

  bool _matchesTitle(DownloadJob job) {
    final pattern = _pattern;
    if (pattern == null) return true;
    final cached = _matches[job.bookId];
    if (cached != null && cached.title == job.title) return cached.matches;
    final matches = pattern.hasMatch(job.title);
    _matches[job.bookId] = (title: job.title, matches: matches);
    return matches;
  }

  DownloadState? status;
  _FailureReason? reason;

  bool get filtered => query.isNotEmpty || status != null || reason != null;
  int get total => counts.values.fold(0, (sum, n) => sum + n);

  int? position(Key key) => key is ValueKey<int> ? _positions[key.value] : null;
  int? index(int id) => _indices[id];

  bool changed(List<DownloadJob> old, List<DownloadJob> next) {
    if (identical(old, next)) return false;
    if (old.length != next.length) return true;
    for (var i = 0; i < next.length; i++) {
      if (!_sameJob(old[i], next[i])) return true;
    }
    return false;
  }

  void rebuild(List<DownloadJob> jobs, {List<DownloadJob>? previous}) {
    version++;
    // Compare against the old positions before replacing the index. A book
    // can move in the queue or acquire a different job under the same ID.
    if (previous != null && selection.active) {
      for (final job in jobs) {
        if (!selection.contains(job.bookId)) continue;
        final old = _indices[job.bookId];
        if (old == null ||
            old >= previous.length ||
            !_sameJob(previous[old], job)) {
          selection.indices.remove(job.bookId);
        }
      }
    }
    _indices.clear();
    for (var i = 0; i < jobs.length; i++) {
      _indices[jobs[i].bookId] = i;
    }
    if (jobs.isEmpty) {
      query = '';
      status = null;
      reason = null;
      searching = false;
    }
    ids.clear();
    _positions.clear();
    counts.clear();
    failures.clear();
    current = null;
    pause = resume = retry = 0;
    if (_matches.isNotEmpty) {
      _matches.removeWhere((id, _) => !_indices.containsKey(id));
    }
    for (final job in jobs) {
      final id = job.bookId;
      if (job.state == DownloadState.queued) current ??= id;
      if (!_matchesTitle(job)) continue;
      counts[job.state] = (counts[job.state] ?? 0) + 1;
      if (status != null && job.state != status) continue;
      if (status == DownloadState.failed) {
        final key = (cause: job.failure);
        failures[key] = (failures[key] ?? 0) + 1;
        // Keep the chosen cause even when a search or retry empties it.
        if (reason != null && key != reason) continue;
      }
      _positions[id] = ids.length;
      ids.add(id);
    }
    selection.indices.removeWhere(
      (id) =>
          !_positions.containsKey(id) || !_selectableJob(jobs[_indices[id]!]),
    );
    final scope = selection.active ? selection.indices : ids;
    for (final id in scope) {
      final job = jobs[_indices[id]!];
      if (_eligible(job, _Transfer.pause)) pause++;
      if (_eligible(job, _Transfer.resume)) resume++;
      if (_eligible(job, _Transfer.retry)) retry++;
    }
  }
}
