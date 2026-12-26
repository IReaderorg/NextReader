part of 'downloads_page.dart';

typedef _QueueActions = ({
  bool any,
  int pause,
  int resume,
  int retry,
  bool busy,
  bool searching,
  bool filtered,
  int version,
  int selected,
});
typedef _QueueBody = ({
  int count,
  int version,
  bool busy,
  bool loading,
  DownloadIssue? problem,
});
typedef _QueuePresentation = ({int revision, int session});
typedef _QueueProgress = ({
  _Transfer action,
  int done,
  int total,
  bool stopping,
  bool finished,
  DownloadIssue? issue,
  String? title,
});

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
  bool _disposed = false, _busy = false, _opening = false;
  final actions = ValueNotifier<_QueueActions>((
    any: false,
    pause: 0,
    resume: 0,
    retry: 0,
    busy: false,
    searching: false,
    filtered: false,
    version: 0,
    selected: 0,
  ));
  final progress = ValueNotifier<_QueueProgress?>(null);
  final body = ValueNotifier<_QueueBody>((
    count: 0,
    version: 0,
    busy: false,
    loading: true,
    problem: null,
  ));

  final _slots = <_QueueSlotState>{};
  final _recent = <int, Book>{};
  StreamSubscription<void>? _changes;
  List<DownloadJob> _jobs = const [];
  int _generation = 0;
  int _revision = -1, _session = 0;
  final _selectedControls = <int, DownloadControl>{};
  // A legacy selection must not become cancellable if a later review
  // discovers token support for a different book.
  final _reviewedIds = <int>{};
  Future<void>? _watchRead;
  Future<void>? _activeLoad;
  bool _loading = false, _scrolling = false;
  bool _scheduled = false, _staleRetried = false;
  final _reads = <int>{};
  DownloadIssue? _loadIssue, _coverIssue;

  bool get watching => _changes != null;
  bool _valid(int generation) => watching && generation == _generation;
  _QueuePresentation get presented => (revision: _revision, session: _session);

  // A menu or confirmation can already have suspended the subscription
  // when the app loses foreground access.
  void background() {
    _session++;
    stopBatch();
  }

  bool Function() _permission() {
    final generation = _generation;
    final session = _session;
    final resuming = !watching;
    return () =>
        !_disposed &&
        current() &&
        _session == session &&
        (_generation == generation ||
            (resuming && _generation == generation + 1));
  }

  void watch(bool visible) {
    if (visible == watching) return;
    _generation++;
    _scrolling = false;
    _loading = false;
    if (!visible) {
      stopBatch();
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
    unawaited(_watchRead = _load());
  }

  void dispose() {
    _disposed = true;
    watch(false);
    _typing?.cancel();
    _selectedControls.clear();
    _reviewedIds.clear();
    _recent.clear();
    _slots.clear();
    search.dispose();
    scroll.dispose();
    actions.dispose();
    body.dispose();
    progress.dispose();
  }

  void retry({required bool restart}) {
    if (_busy || _loading || !watching || !current()) return;
    if (restart && (!canRestart || view.changed(_jobs, service.queue.jobs))) {
      onIssue(const DownloadException(DownloadIssue.stale));
      return;
    }
    _generation++;
    _staleRetried = false;
    _coverIssue = null;
    unawaited(_load(restart: restart));
  }

  bool get canRestart =>
      service.queue.issue != null &&
      !view.selection.active &&
      !view.searching &&
      !view.filtered;

  Future<void> _load({bool restart = false}) async {
    final generation = _generation;
    _loading = true;
    _loadIssue = null;
    // Hiding the route retires its UI, not an already dispatched restart.
    // Don't let a returning read expose Retry before that command settles.
    final pending = _activeLoad;
    if (pending != null) {
      await pending;
      if (!_valid(generation)) return;
      // Another waiter from this visit already started the fresh read.
      if (_activeLoad case final next?) {
        await next;
        return;
      }
    }
    final read = _readQueue(generation, restart).whenComplete(() {
      _activeLoad = null;
    });
    _activeLoad = read;
    await read;
  }

  Future<void> _readQueue(int generation, bool restart) async {
    try {
      if (restart) {
        await service.queue.retry();
      } else {
        await service.queue.load();
      }
    } catch (error) {
      if (!_valid(generation)) return;
      _loadIssue = error is DownloadException
          ? error.issue
          : DownloadIssue.storage;
    }
    if (!_valid(generation)) return;
    _loading = false;
    _publish();
  }

  void _publish({bool rebuild = false}) {
    if (_disposed) return;
    final next = service.queue.jobs;
    final changed = view.changed(_jobs, next);
    if (rebuild || changed) {
      view.rebuild(next, previous: _jobs);
      _selectedControls.removeWhere((id, _) => !view.selection.contains(id));
      _reviewedIds.retainAll(view.selection.indices);
    }
    if (changed && _jobs.isNotEmpty) _anchorVisibleBook();
    _jobs = next;
    _revision = service.queue.revision;
    // The empty state removes the list before a drag or fling can report
    // ScrollEnd, even when jobs outside the current filter remain.
    if (view.ids.isEmpty) _scrolling = false;
    if (_jobs.isEmpty) {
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
      filtered: view.filtered,
      version: view.version,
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

  void filter(DownloadState? status, {_FailureReason? reason}) {
    if (_disposed || _busy || !current() || view.selection.active) return;
    view.status = status;
    view.reason = status == DownloadState.failed ? reason : null;
    _refilter();
  }

  void showSearch(bool open, {bool reset = false}) {
    if (_disposed || _busy || !current() || view.selection.active) return;
    _typing?.cancel();
    if (reset) {
      view.status = null;
      view.reason = null;
    }
    view.searching = open;
    if (!open) {
      search.clear();
      view.query = '';
    }
    _refilter();
  }

  void searchChanged(String value) {
    if (_disposed || _busy || !current() || !view.searching) return;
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
    (id) =>
        !view.selection.contains(id) && _selectableJob(_jobs[view.index(id)!]),
  );

  bool get canCancelSelection =>
      service.queue.supportsReviewedControls &&
      view.selection.active &&
      _reviewedIds.length == view.selection.count &&
      _selectedControls.length == view.selection.count;

  void select(
    int? id, {
    bool all = false,
    _QueuePresentation? shown,
    DownloadJob? displayed,
  }) {
    if (_disposed || !current()) return;
    if (_busy) return;
    final snapshot = shown ?? presented;
    if (_typing?.isActive == true) {
      _typing?.cancel();
      view.query = search.text.trim();
      _refilter();
      if (id != null && !view.ids.contains(id)) return;
    }
    if (!all && (id == null || view.selection.contains(id))) {
      if (id == null) {
        view.selection.clear();
      } else {
        view.selection.toggle(id);
      }
      _publish(rebuild: true);
      return;
    }
    if (id != null) {
      final index = view.index(id);
      if (index == null ||
          view.position(ValueKey(id)) == null ||
          !_selectableJob(_jobs[index]) ||
          (displayed != null && !_sameJob(displayed, _jobs[index]))) {
        return;
      }
    }
    // Review only new selections. Progress may move the queue clock while
    // the reader picks other books, but cannot replace an earlier approval.
    final additions = [
      if (id != null)
        _jobs[view.index(id)!]
      else
        for (final book in view.ids)
          if (!view.selection.contains(book) &&
              _selectableJob(_jobs[view.index(book)!]))
            _jobs[view.index(book)!],
    ];
    if (additions.isEmpty) return;
    final permitted = _permission();
    final version = view.version;
    unawaited(
      run(() async {
        if (snapshot != presented || version != view.version) {
          throw const DownloadException(DownloadIssue.stale);
        }
        final controls = await service.queue.reviewControls(
          revision: snapshot.revision,
          bookIds: [for (final job in additions) job.bookId],
        );
        if (!permitted()) return;
        if (version != view.version || additions.any((job) => !_matches(job))) {
          throw const DownloadException(DownloadIssue.stale);
        }
        _selectedControls.addAll(controls);
        if (service.queue.supportsReviewedControls) {
          _reviewedIds.addAll(controls.keys);
        }
        view.selection.indices.addAll(controls.keys);
      }),
    );
  }

  Future<void> run(Future<void> Function() action) async {
    if (_disposed || _busy || !current()) return;
    dismissBatch();
    final selecting = view.selection.active;
    final permitted = _permission();
    _busy = true;
    _publish();
    try {
      await action();
    } catch (error) {
      if (!_disposed && current()) {
        final issue = error is DownloadException ? error.issue : null;
        final queueIssue = service.queue.issue;
        // The inline live region already announces a failed verification.
        // Use the snackbar only if another queue error takes precedence.
        if (issue == DownloadIssue.verification &&
            (queueIssue == null || queueIssue == issue)) {
          _loadIssue = issue;
        } else {
          onIssue(error);
          if (issue == DownloadIssue.stale && permitted()) {
            _refreshStale();
          }
        }
      }
    } finally {
      _busy = false;
      if (!_disposed) _publish(rebuild: selecting || view.selection.active);
    }
  }

  // Paused queues have no polling deadline. Refresh once after a rejected
  // command without resuming a worker or replaying the command.
  void _refreshStale() {
    if (!_disposed && !_loading && watching && current()) unawaited(_load());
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

  bool _matches(DownloadJob displayed) {
    final latest = _latest(displayed.bookId);
    return latest != null &&
        _sameJob(displayed, latest) &&
        view.position(ValueKey(displayed.bookId)) != null;
  }

  Future<void> openDetails(
    BuildContext context,
    DownloadJob displayed,
    Book? artworkBook,
    _QueuePresentation snapshot,
  ) async {
    if (_opening ||
        _disposed ||
        !watching ||
        !context.mounted ||
        displayed.failure == DownloadFailure.changed) {
      return;
    }
    final settings = ReadingScope.maybeOf(context);
    if (settings == null || settings.incognito) return;
    final openBook = context
        .getInheritedWidgetOfExactType<DownloadScope>()
        ?.onOpenBook;
    if (openBook == null) return;
    final permitted = _permission();
    final version = view.version;
    bool active() =>
        context.mounted &&
        permitted() &&
        context.getInheritedWidgetOfExactType<DownloadScope>()?.onOpenBook ==
            openBook &&
        !_busy &&
        !view.selection.active &&
        view.version == version &&
        search.text.trim() == view.query &&
        !settings.incognito &&
        identical(
          context.getInheritedWidgetOfExactType<ReadingScope>()?.notifier,
          settings,
        );
    bool sameRow() =>
        !_loading &&
        snapshot == presented &&
        snapshot.revision == service.queue.revision &&
        _matches(displayed);
    if (!active()) return;
    if (!sameRow()) {
      onIssue(const DownloadException(DownloadIssue.stale));
      return;
    }

    // Cover summaries can predate an edition change or be absent by choice.
    // Resolve only the requested ID without issuing a queue command.
    _opening = true;
    try {
      await openBookById(
        context,
        library: service.library,
        id: displayed.bookId,
        current: active,
        open: (book, stillCurrent) async {
          if (!context.mounted || !stillCurrent()) return;
          if (!sameRow() ||
              book.title != displayed.title ||
              artworkBook != null &&
                  (artworkBook.id != book.id ||
                      artworkBook.title != book.title ||
                      artworkBook.author != book.author ||
                      artworkBook.sourceId != book.sourceId ||
                      artworkBook.isLocal != book.isLocal)) {
            onIssue(const DownloadException(DownloadIssue.stale));
            return;
          }
          await openBook(context, book);
        },
      );
    } finally {
      _opening = false;
    }
  }

  Future<void> one(
    DownloadJob displayed,
    DownloadAction action,
    _QueuePresentation snapshot,
  ) {
    final version = view.version;
    final permitted = _permission();
    void requireRow() {
      if (snapshot.session != _session ||
          view.version != version ||
          view.selection.active ||
          search.text.trim() != view.query ||
          !_matches(displayed)) {
        throw const DownloadException(DownloadIssue.stale);
      }
    }

    return run(() async {
      requireRow();
      final id = displayed.bookId;
      final controls = await service.queue.reviewControls(
        revision: snapshot.revision,
        bookIds: [id],
        // Only this explicit one-book action may open verification.
        verification:
            action == DownloadAction.resume &&
            displayed.failure == DownloadFailure.verification,
      );
      if (!permitted()) return;
      requireRow();
      await controls[id]!(action);
    });
  }

  void stopBatch() {
    if (_disposed) return;
    final batch = progress.value;
    if (batch == null || batch.finished || batch.stopping) return;
    progress.value = (
      action: batch.action,
      done: batch.done,
      total: batch.total,
      stopping: true,
      finished: false,
      issue: null,
      title: null,
    );
  }

  void dismissBatch() {
    if (!_disposed && progress.value?.finished == true) progress.value = null;
  }

  // Both cancellation dialogs suspend observation. Even legacy clear-all
  // checks the in-memory revision, so refresh it before issuing the command.
  Future<bool> _currentAfterReview(
    _QueuePresentation snapshot,
    Future<void>? before,
  ) async {
    if (_disposed || !current() || snapshot.session != _session) return false;
    final allowed = _permission();
    await WidgetsBinding.instance.endOfFrame;
    if (!allowed() || !watching) return false;
    await (identical(before, _watchRead) ? _load() : _watchRead);
    if (!allowed()) return false;
    if (_loadIssue case final issue?) throw DownloadException(issue);
    if (snapshot != presented || snapshot.revision != service.queue.revision) {
      throw const DownloadException(DownloadIssue.stale);
    }
    return true;
  }

  Future<void> transfer(
    _Transfer action,
    _QueueActions shown,
    _QueuePresentation snapshot, {
    required Future<bool> Function(List<DownloadJob>) confirmCancel,
  }) async {
    // Never widen an old menu command to the jobs that happen to be present
    // when the popup closes. Only the displayed status and title matches count.
    if (snapshot.session != _session ||
        shown.version != view.version ||
        search.text.trim() != view.query ||
        shown.selected != view.selection.count ||
        _typing?.isActive == true) {
      throw const DownloadException(DownloadIssue.stale);
    }
    final selected = shown.selected > 0;
    final cancelling = action == _Transfer.cancel;
    if (cancelling && (!selected || !canCancelSelection)) {
      throw const DownloadException(DownloadIssue.stale);
    }
    final targets = <DownloadJob>[];
    for (final id in view.ids) {
      if (selected && !view.selection.contains(id)) continue;
      final job = _jobs[view.index(id)!];
      if (_eligible(job, action)) targets.add(job);
    }
    final expected = switch (action) {
      _Transfer.pause => shown.pause,
      _Transfer.resume => shown.resume,
      _Transfer.retry => shown.retry,
      _Transfer.cancel => shown.selected,
    };
    if (targets.isEmpty || targets.length != expected) {
      throw const DownloadException(DownloadIssue.stale);
    }
    late final Map<int, DownloadControl> reviewed;
    if (cancelling) {
      final frozen = Map<int, DownloadControl>.of(_selectedControls);
      bool unchanged() =>
          canCancelSelection &&
          snapshot == presented &&
          snapshot.revision == service.queue.revision &&
          shown.version == view.version &&
          shown.selected == view.selection.count &&
          search.text.trim() == view.query &&
          _typing?.isActive != true &&
          targets.every(
            (job) =>
                view.selection.contains(job.bookId) &&
                _reviewedIds.contains(job.bookId) &&
                frozen[job.bookId] != null &&
                identical(frozen[job.bookId], _selectedControls[job.bookId]) &&
                _matches(job),
          );
      if (!unchanged()) throw const DownloadException(DownloadIssue.stale);
      final before = _watchRead;
      if (!await confirmCancel(targets) ||
          !await _currentAfterReview(snapshot, before) ||
          _disposed ||
          !current()) {
        return;
      }
      if (!unchanged()) throw const DownloadException(DownloadIssue.stale);
      reviewed = frozen;
    }
    final permitted = _permission();
    var done = 0;
    void publish({bool finished = false, DownloadIssue? issue}) {
      if (_disposed) return;
      progress.value = (
        action: action,
        done: done,
        total: targets.length,
        stopping: done < targets.length && finished && issue == null,
        finished: finished,
        issue: issue,
        title: issue == null ? null : targets[done].title,
      );
      if (issue == DownloadIssue.stale && permitted()) _refreshStale();
    }

    publish();
    final Map<int, DownloadControl> controls;
    try {
      controls = cancelling
          ? reviewed
          : selected
          ? _selectedControls
          : await service.queue.reviewControls(
              revision: snapshot.revision,
              bookIds: [for (final job in targets) job.bookId],
            );
    } catch (error) {
      publish(
        finished: true,
        issue: permitted() && progress.value?.stopping != true
            ? (error is DownloadException ? error.issue : DownloadIssue.storage)
            : null,
      );
      return;
    }
    for (final displayed in targets) {
      if (_disposed) return;
      if (!permitted() || progress.value?.stopping == true) {
        publish(finished: true);
        return;
      }
      final id = displayed.bookId;
      final job = _latest(id);
      final control = controls[id];
      if (control == null ||
          job == null ||
          !_sameJob(displayed, job) ||
          !_eligible(job, action) ||
          view.position(ValueKey(id)) == null ||
          search.text.trim() != view.query ||
          (selected && !view.selection.contains(id)) ||
          (cancelling &&
              (!service.queue.supportsReviewedControls ||
                  !_reviewedIds.contains(id) ||
                  !identical(control, _selectedControls[id])))) {
        publish(finished: true, issue: DownloadIssue.stale);
        return;
      }
      try {
        await control(switch (action) {
          _Transfer.pause => DownloadAction.pause,
          _Transfer.cancel => DownloadAction.cancel,
          _Transfer.resume || _Transfer.retry => DownloadAction.resume,
        });
      } catch (error) {
        if (selected &&
            error is DownloadException &&
            error.issue == DownloadIssue.stale) {
          view.selection.indices.remove(id);
          _selectedControls.remove(id);
        }
        publish(
          finished: true,
          issue: error is DownloadException
              ? error.issue
              : DownloadIssue.storage,
        );
        return;
      }
      if (_disposed) return;
      done++;
      if (selected) view.selection.indices.remove(id);
      if (done == targets.length || progress.value?.stopping == true) {
        publish(finished: true);
        return;
      }
      publish();
      // Give stop and lifecycle events a turn even with synchronous adapters.
      await Future<void>.delayed(Duration.zero);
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
      if (id == null || !slot.mounted || view.position(ValueKey(id)) == null) {
        continue;
      }
      final box = slot.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) continue;
      final start = viewport.getOffsetToReveal(box, 0).offset;
      if (start + box.size.height <= before ||
          start >= before + position.viewportDimension) {
        continue;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_valid(generation) ||
            _scrolling ||
            view.version != version ||
            !slot.mounted ||
            slot.widget.bookId != id ||
            !box.attached ||
            !viewport.attached ||
            scroll.positions.length != 1 ||
            scroll.position != position ||
            position.pixels != before) {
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
  bool get _canRead =>
      artwork &&
      watching &&
      !_loading &&
      !_reads.contains(_generation) &&
      _reads.length < 2 &&
      !_scrolling &&
      _loadIssue == null &&
      _coverIssue == null;

  void _scheduleBooks() {
    if (!_canRead || _scheduled || !_slots.any((slot) => slot.needsBook)) {
      return;
    }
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
    bool needed() =>
        _valid(generation) &&
        _slots.any((slot) => slot.needsBook && ids.contains(slot.job!.bookId));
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
        _coverIssue = error is StaleShelf
            ? DownloadIssue.stale
            : DownloadIssue.storage;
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
  final _progress = ValueNotifier<DownloadJob?>(null);
  Book? _book;
  _QueuePresentation? _pressed;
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
    _progress.dispose();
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
              (_revision == owner._generation && previous?.bookId == next.bookId
                  ? _book
                  : null);
    _revision = owner._generation;
    final changed =
        _busy != owner._busy ||
        _selected != selected ||
        _selecting != selecting ||
        _active != active ||
        book != _book ||
        (previous == null || next == null
            ? previous != next
            : !_sameJob(previous, next));
    job = next;
    _active = active;
    _busy = owner._busy;
    _selected = selected;
    _selecting = selecting;
    _book = book;
    // Only monotonic progress on the same queued job can bypass a row
    // rebuild. State changes, restarts and replacements refresh all actions.
    if (changed || previous?.completed != next?.completed) {
      _progress.value = next;
    }
    return changed;
  }

  void update() {
    if (_sync()) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final item = job;
    if (item == null) return const SizedBox.shrink();
    // Pin touch and long-press actions before a poll can replace an
    // identical-looking job. Keyboard actions use the displayed snapshot
    // immediately, without rebuilding every row on each progress tick.
    final owner = widget.owner;
    return Listener(
      onPointerDown: (_) => _pressed = owner.presented,
      onPointerUp: (_) => scheduleMicrotask(() => _pressed = null),
      onPointerCancel: (_) => _pressed = null,
      child: _DownloadRow(
        key: ValueKey(item.bookId),
        owner: owner,
        presented: () => _pressed ?? owner.presented,
        job: item,
        progress: _progress,
        book: _book,
        artwork: owner.artwork,
        active: _active,
        player: widget.bookId == null,
      ),
    );
  }
}
