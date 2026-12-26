part of 'downloads_page.dart';

typedef _QueueActions = ({bool any, bool pause, bool resume, bool retry});
typedef _QueueBody = ({int count, bool loading, DownloadIssue? problem});

/// One subscription per visible route. The engine already supplies all row
/// text and progress. Book summaries are only needed for mounted cover slots.
final class _QueueWindow {
  _QueueWindow(this.service, {required this.artwork});

  final SourceLibrary service;
  final bool artwork;
  final actions = ValueNotifier<_QueueActions>((
    any: false, pause: false, resume: false, retry: false,
  ));
  final body = ValueNotifier<_QueueBody>((count: 0, loading: true, problem: null));

  final _slots = <_QueueSlotState>{};
  final _recent = <int, Book>{};
  StreamSubscription<void>? _changes;
  List<DownloadJob> _jobs = const [];
  int _current = -1;
  int _generation = 0;
  bool _loading = false, _scrolling = false;
  bool _scheduled = false, _staleRetried = false;
  final _reads = <int>{};
  DownloadIssue? _loadIssue, _coverIssue;

  bool get watching => _changes != null;
  bool _valid(int generation) => watching && generation == _generation;

  void watch(bool visible) {
    if (visible == watching) return;
    _generation++;
    _scrolling = false;
    _loading = false;
    if (!visible) {
      final subscription = _changes;
      _changes = null;
      _recent.clear();
      unawaited(subscription?.cancel());
      return;
    }
    _changes = service.queue.changes.listen((_) {
      if (!watching || _loading) return;
      _loadIssue = null;
      _publish();
    });
    _staleRetried = false;
    _coverIssue = null;
    if (_jobs.isEmpty && service.queue.jobs.isNotEmpty) _publish();
    unawaited(_load());
  }

  void dispose() {
    watch(false);
    _recent.clear();
    _slots.clear();
    actions.dispose();
    body.dispose();
  }

  void retry() {
    if (_loading || !watching) return;
    _generation++;
    _staleRetried = false;
    _coverIssue = null;
    unawaited(_load(restart: service.queue.issue != null));
  }

  Future<void> _load({bool restart = false}) async {
    final generation = _generation;
    _loading = true;
    _loadIssue = null;
    try {
      if (restart) {
        await service.queue.retry();
      } else {
        await service.queue.load();
      }
    } catch (error) {
      if (!_valid(generation)) return;
      _loadIssue = error is DownloadException ? error.issue : DownloadIssue.storage;
    }
    if (!_valid(generation)) return;
    _loading = false;
    _publish();
  }

  void _publish() {
    _jobs = service.queue.jobs;
    if (_jobs.isEmpty) {
      _scrolling = false;
      _coverIssue = null;
      _recent.clear();
    }
    _current = -1;
    var resume = false, retry = false;
    for (var i = 0; i < _jobs.length; i++) {
      final job = _jobs[i];
      if (job.state == DownloadState.queued) {
        if (_current < 0) _current = i;
      } else if (job.failure != DownloadFailure.verification) {
        // Only a deliberate Resume on that book may open verification.
        resume = true;
        if (job.state == DownloadState.failed) retry = true;
      }
      if (_current >= 0 && retry) break;
    }
    actions.value = (
      any: _jobs.isNotEmpty, pause: _current >= 0, resume: resume, retry: retry,
    );
    body.value = (
      count: _jobs.length,
      loading: _jobs.isEmpty && _loading,
      problem: service.queue.issue ?? _loadIssue ?? _coverIssue,
    );
    for (final slot in _slots) {
      slot.update();
    }
    _scheduleBooks();
  }

  bool scrolled(ScrollNotification event) {
    if (event.depth != 0) return false;
    if (event is ScrollStartNotification) {
      _scrolling = true;
    } else if (event is ScrollEndNotification) {
      _scrolling = false;
      _scheduleBooks();
    }
    return false;
  }

  // A retired shelfPage call cannot be cancelled. Leave room for one
  // current request without accumulating work across rapid hide/show cycles.
  bool get _canRead => artwork && watching && !_loading &&
      !_reads.contains(_generation) && _reads.length < 2 && !_scrolling &&
      _loadIssue == null && _coverIssue == null;

  void _scheduleBooks() {
    if (!_canRead || _scheduled || !_slots.any((slot) => slot.needsBook)) return;
    _scheduled = true;
    // Combine rows built for this viewport, including the pinned duplicate.
    // Fling-only cells leave the tree before the next request is assembled.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_canRead) return;
      final ids = <int>{};
      for (final slot in _slots) {
        if (slot.needsBook) ids.add(slot.job!.bookId);
        if (ids.length == 24) break;
      }
      if (ids.isNotEmpty) unawaited(_readBooks(ids, _generation));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _readBooks(Set<int> ids, int generation) async {
    _reads.add(generation);
    bool needed() => _valid(generation) && _slots.any(
      (slot) => slot.needsBook && ids.contains(slot.job!.bookId),
    );
    try {
      final requested = ids.toList(growable: false);
      final page = await service.library.shelfPage(requested);
      if (!needed()) return;
      if (page.length != requested.length) throw const StaleShelf();
      for (var i = 0; i < requested.length; i++) {
        if (page[i].id != requested[i]) throw const StaleShelf();
      }
      final mounted = {for (final slot in _slots) slot.job?.bookId};
      for (final book in page) {
        if (!mounted.contains(book.id)) continue;
        _recent.remove(book.id);
        if (_recent.length >= 48) _recent.remove(_recent.keys.first);
        _recent[book.id] = book;
      }
      for (final slot in _slots) {
        if (slot.needsBook) slot.update();
      }
    } catch (error) {
      if (!needed()) return;
      if (error is StaleShelf && !_staleRetried) {
        // A book disappeared. Refresh the actual queue once, then form a
        // new request from surviving slots, never from the stale ID list.
        _staleRetried = true;
        await _load();
      } else {
        _coverIssue = error is StaleShelf ? DownloadIssue.stale : DownloadIssue.storage;
        _publish();
      }
    } finally {
      _reads.remove(generation);
      _scheduleBooks();
    }
  }
}

/// A null index follows the active book. List slots follow their index so
/// insertion, removal and reordering also work with the same item count.
class _QueueSlot extends StatefulWidget {
  const _QueueSlot(this.owner, this.index);

  final _QueueWindow owner;
  final int? index;

  @override
  State<_QueueSlot> createState() => _QueueSlotState();
}

class _QueueSlotState extends State<_QueueSlot> {
  DownloadJob? job;
  Book? _book;
  bool _active = false;
  int _revision = -1;

  bool get needsBook => job != null && _book == null;

  @override
  void initState() {
    super.initState();
    widget.owner._slots.add(this);
    _sync();
    widget.owner._scheduleBooks();
  }

  @override
  void didUpdateWidget(_QueueSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.owner != widget.owner) {
      oldWidget.owner._slots.remove(this);
      _book = null;
      widget.owner._slots.add(this);
    }
    _sync();
    widget.owner._scheduleBooks();
  }

  @override
  void dispose() {
    widget.owner._slots.remove(this);
    super.dispose();
  }

  bool _sync() {
    final owner = widget.owner;
    final index = widget.index ?? (owner._current < 0 ? 0 : owner._current);
    final next = index < owner._jobs.length ? owner._jobs[index] : null;
    final previous = job;
    final active = next != null && index == owner._current;
    final book = next == null
        ? null
        : owner._recent[next.bookId] ??
            (_revision == owner._generation && previous?.bookId == next.bookId ? _book : null);
    _revision = owner._generation;
    final changed = _active != active || book != _book ||
        previous?.bookId != next?.bookId || previous?.state != next?.state ||
        previous?.completed != next?.completed || previous?.total != next?.total ||
        previous?.failure != next?.failure || previous?.title != next?.title;
    job = next;
    _active = active;
    _book = book;
    return changed;
  }

  void update() {
    if (_sync()) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final item = job;
    if (item == null) return const SizedBox.shrink();
    return _DownloadRow(
      key: ValueKey(item.bookId),
      service: widget.owner.service,
      job: item,
      book: _book,
      artwork: widget.owner.artwork,
      active: _active,
      player: widget.index == null,
    );
  }
}
