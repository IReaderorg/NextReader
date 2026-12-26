part of 'downloads_page.dart';

enum _Transfer { pause, resume, retry }

bool _eligible(DownloadJob job, _Transfer action, {required bool selected}) {
  if (job.failure == DownloadFailure.verification) return false;
  return switch (action) {
    _Transfer.pause => job.state == DownloadState.queued,
    _Transfer.resume => job.state == DownloadState.paused ||
        (!selected && job.state == DownloadState.failed),
    _Transfer.retry => job.state == DownloadState.failed,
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
  int version = 0;
  int? current;
  bool pause = false, resume = false, retry = false;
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

  bool get filtered => query.isNotEmpty || status != null;
  int get total => counts.values.fold(0, (sum, n) => sum + n);

  int? position(Key key) => key is ValueKey<int> ? _positions[key.value] : null;
  int? index(int id) => _indices[id];

  bool changed(List<DownloadJob> old, List<DownloadJob> next) {
    if (identical(old, next)) return false;
    if (old.length != next.length) return true;
    for (var i = 0; i < next.length; i++) {
      final a = old[i], b = next[i];
      if (a.bookId != b.bookId ||
          a.state != b.state ||
          a.title != b.title ||
          a.failure != b.failure) {
        return true;
      }
    }
    return false;
  }

  void rebuild(List<DownloadJob> jobs) {
    version++;
    _indices.clear();
    for (var i = 0; i < jobs.length; i++) {
      _indices[jobs[i].bookId] = i;
    }
    if (selection.active) selection.restrict(_indices.keys);
    if (jobs.isEmpty) {
      query = '';
      status = null;
      searching = false;
    }
    ids.clear();
    _positions.clear();
    counts.clear();
    current = null;
    pause = resume = retry = false;
    final selected = selection.active;
    if (_matches.isNotEmpty) {
      _matches.removeWhere((id, _) => !_indices.containsKey(id));
    }
    for (final job in jobs) {
      final id = job.bookId;
      if (job.state == DownloadState.queued) current ??= id;
      final marked = selection.contains(id);
      if (!selected || marked) {
        pause |= _eligible(job, _Transfer.pause, selected: selected);
        resume |= _eligible(job, _Transfer.resume, selected: selected);
        retry |= _eligible(job, _Transfer.retry, selected: selected);
      }
      final matches = _matchesTitle(job);
      if (matches) counts[job.state] = (counts[job.state] ?? 0) + 1;
      // A selected job may change state while the list is filtered. Keep it
      // visible until it leaves the queue or the selection is dismissed.
      if (!marked && (!matches || (status != null && job.state != status))) {
        continue;
      }
      _positions[id] = ids.length;
      ids.add(id);
    }
  }
}
