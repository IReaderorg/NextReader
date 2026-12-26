part of 'downloads_page.dart';

typedef _QueueActions = ({
  bool any, bool pause, bool resume, bool retry, bool busy, bool searching, int selected,
});
typedef _QueueBody = ({int count, int version, bool busy, bool loading, DownloadIssue? problem});

/// One subscription per visible route. The engine already supplies all row
/// text and progress. Book summaries are only needed for mounted cover slots.
final class _QueueWindow {
  _QueueWindow(
    this.service, {
    required this.artwork,
    required this.current,
    required this.onIssue,
  });

  final SourceLibrary service;
  final bool artwork;
  final bool Function() current;
  final ValueChanged<Object> onIssue;
  final view = _QueueView();
  final scroll = ScrollController(keepScrollOffset: false);
  final search = TextEditingController();
  Timer? _typing;
  bool _disposed = false, _busy = false;
  final actions = ValueNotifier<_QueueActions>((
    any: false, pause: false, resume: false, retry: false,
    busy: false, searching: false, selected: 0,
  ));
  final body = ValueNotifier<_QueueBody>((
    count: 0, version: 0, busy: false, loading: true, problem: null,
  ));

  final _slots = <_QueueSlotState>{};
  final _recent = <int, Book>{};
  StreamSubscription<void>? _changes;
  List<DownloadJob> _jobs = const [];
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
    _disposed = true;
    watch(false);
    _typing?.cancel();
    _recent.clear();
    _slots.clear();
    search.dispose();
    scroll.dispose();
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

  void _publish({bool rebuild = false}) {
    if (_disposed) return;
    final next = service.queue.jobs;
    final changed = view.changed(_jobs, next);
    if (rebuild || changed) view.rebuild(next);
    if (changed && _jobs.isNotEmpty) _anchorVisibleBook();
    _jobs = next;
    if (_jobs.isEmpty) {
      _scrolling = false;
      _coverIssue = null;
      _recent.clear();
      _typing?.cancel();
      if (search.text.isNotEmpty) search.clear();
    }
    actions.value = (
      any: _jobs.isNotEmpty,
      pause: view.pause,
      resume: view.resume,
      retry: view.retry,
      busy: _busy,
      searching: view.searching,
      selected: view.selection.count,
    );
    body.value = (
      count: _jobs.length,
      version: view.version,
      busy: _busy,
      loading: _jobs.isEmpty && _loading,
      problem: service.queue.issue ?? _loadIssue ?? _coverIssue,
    );
    for (final slot in _slots) {
      slot.update();
    }
    _scheduleBooks();
  }

  void _refilter() {
    if (_disposed) return;
    if (scroll.hasClients) scroll.jumpTo(0);
    _publish(rebuild: true);
  }

  void filter(DownloadState? status) {
    if (_disposed || !current() || view.selection.active) return;
    view.status = status;
    _refilter();
  }

  void showSearch(bool open, {bool reset = false}) {
    if (_disposed || !current() || view.selection.active) return;
    _typing?.cancel();
    if (reset) view.status = null;
    view.searching = open;
    if (!open) {
      search.clear();
      view.query = '';
    }
    _refilter();
  }

  void searchChanged(String value) {
    _typing?.cancel();
    void apply() {
      if (_disposed || !view.searching || view.selection.active) return;
      final query = value.trim();
      if (query == view.query) return;
      view.query = query;
      _refilter();
    }

    if (_jobs.length > 300 && value.isNotEmpty) {
      _typing = Timer(const Duration(milliseconds: 140), apply);
    } else {
      apply();
    }
  }

  bool get canSelect => view.ids.any(
    (id) => !view.selection.contains(id) &&
        _jobs[view.index(id)!].failure != DownloadFailure.verification,
  );

  void select(int? id, {bool all = false}) {
    if (_disposed || !current()) return;
    if (_busy && (id != null || all)) return;
    if (_typing?.isActive == true) {
      _typing?.cancel();
      view.query = search.text.trim();
      _refilter();
      if (id != null && !view.ids.contains(id)) return;
    }
    if (all) {
      view.selection.all(
        view.ids.where((id) =>
            _jobs[view.index(id)!].failure != DownloadFailure.verification),
      );
    } else if (id == null) {
      view.selection.clear();
    } else {
      final index = view.index(id);
      if (index == null ||
          (_jobs[index].failure == DownloadFailure.verification &&
              !view.selection.contains(id))) {
        return;
      }
      view.selection.toggle(id);
    }
    _publish(rebuild: true);
  }

  Future<void> run(Future<void> Function() action) async {
    if (_disposed || _busy || !current()) return;
    final selecting = view.selection.active;
    _busy = true;
    _publish();
    try {
      await action();
    } catch (error) {
      if (!_disposed && current()) onIssue(error);
    } finally {
      _busy = false;
      if (!_disposed) _publish(rebuild: selecting);
    }
  }

  DownloadJob? _latest(int id) {
    final jobs = service.queue.jobs;
    final index = view.index(id);
    if (index != null && index < jobs.length && jobs[index].bookId == id) {
      return jobs[index];
    }
    for (final job in jobs) {
      if (job.bookId == id) return job;
    }
    return null;
  }

  Future<void> one(
    DownloadJob displayed,
    Future<void> Function(int) action,
  ) => run(() async {
    final id = displayed.bookId;
    final latest = _latest(id);
    if (latest == null ||
        latest.state != displayed.state ||
        latest.failure != displayed.failure) {
      throw const DownloadException(DownloadIssue.stale);
    }
    // Only this explicit one-book path may resume a verification prompt.
    await action(id);
  });

  Future<void> transfer(_Transfer action, {required bool selected}) async {
    final queue = service.queue;
    final jobs = queue.jobs;
    if (!selected && !jobs.any((job) => job.failure == DownloadFailure.verification)) {
      switch (action) {
        case _Transfer.pause:
          await queue.pauseAll();
        case _Transfer.resume:
          await queue.resumeAll();
        case _Transfer.retry:
          await queue.retryFailed();
      }
      return;
    }

    // Never initiate verification through a bulk command. Keep the requested
    // IDs stable and check each latest status before issuing the next action.
    final generation = _generation;
    final resuming = !watching;
    final ids = [
      for (final job in jobs)
        if ((!selected || view.selection.contains(job.bookId)) &&
            _eligible(job, action, selected: selected))
          job.bookId,
    ];
    if (ids.isEmpty) throw const DownloadException(DownloadIssue.stale);
    for (final id in ids) {
      if (_disposed || !current() || selected && !view.selection.active) return;
      // A popup can return before the route has resumed its subscription.
      if (_generation != generation && !(resuming && _generation == generation + 1)) {
        throw const DownloadException(DownloadIssue.stale);
      }
      final job = _latest(id);
      if (job == null || !_eligible(job, action, selected: selected)) {
        throw const DownloadException(DownloadIssue.stale);
      }
      if (action == _Transfer.pause) {
        await queue.pause(id);
      } else {
        await queue.resume(id);
      }
      if (selected) view.selection.indices.remove(id);
    }
  }

  // Finishing a job above the viewport can otherwise move every visible
  // book by one row. Progress-only updates and user scrolling skip this path.
  void _anchorVisibleBook() {
    if (_scrolling || scroll.positions.length != 1) return;
    final position = scroll.position;
    if (!position.hasContentDimensions || position.pixels <= 0) return;
    final before = position.pixels;
    final version = view.version;
    final generation = _generation;
    for (final slot in _slots) {
      final id = slot.widget.bookId;
      if (id == null || !slot.mounted || view.position(ValueKey(id)) == null) continue;
      final box = slot.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) continue;
      final start = viewport.getOffsetToReveal(box, 0).offset;
      if (start + box.size.height <= before || start >= before + position.viewportDimension) {
        continue;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_valid(generation) || _scrolling || view.version != version ||
            !slot.mounted || slot.widget.bookId != id || !box.attached ||
            !viewport.attached || scroll.positions.length != 1 ||
            scroll.position != position || position.pixels != before) {
          return;
        }
        final delta = viewport.getOffsetToReveal(box, 0).offset - start;
        if (delta.abs() < .5) return;
        final target = (before + delta)
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
        if (target != before) position.jumpTo(target);
      });
      return;
    }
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

/// A null book ID follows the first active download. Rows retain their own
/// state and focus when a different job changes position or leaves the queue.
class _QueueSlot extends StatefulWidget {
  const _QueueSlot(this.owner, this.bookId);

  final _QueueWindow owner;
  final int? bookId;

  @override
  State<_QueueSlot> createState() => _QueueSlotState();
}

class _QueueSlotState extends State<_QueueSlot> {
  DownloadJob? job;
  Book? _book;
  bool _active = false, _busy = false, _selected = false, _selecting = false;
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
    final id = widget.bookId ?? owner.view.current;
    final index = id == null ? null : owner.view.index(id);
    final next = index == null ? null : owner._jobs[index];
    final previous = job;
    final active = next != null && id == owner.view.current;
    final selected = id != null && owner.view.selection.contains(id);
    final selecting = owner.view.selection.active;
    final book = next == null
        ? null
        : owner._recent[next.bookId] ??
            (_revision == owner._generation && previous?.bookId == next.bookId ? _book : null);
    _revision = owner._generation;
    final changed = _busy != owner._busy || _selected != selected ||
        _selecting != selecting || _active != active || book != _book ||
        previous?.bookId != next?.bookId || previous?.state != next?.state ||
        previous?.completed != next?.completed || previous?.total != next?.total ||
        previous?.failure != next?.failure || previous?.title != next?.title;
    job = next;
    _busy = owner._busy;
    _selected = selected;
    _selecting = selecting;
    _book = book;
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
      owner: widget.owner,
      job: item,
      book: _book,
      artwork: widget.owner.artwork,
      active: _active,
      player: widget.bookId == null,
    );
  }
}
