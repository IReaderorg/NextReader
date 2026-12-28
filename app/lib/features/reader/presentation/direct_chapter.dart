part of 'reader_page.dart';

/// A downloaded chapter has a scoped heading review with a current count.
/// Missing content and older hosts use the regular catalog opening flow.
Future<ChapterInfo?> _downloadedHeading(
  ReaderBookmarkStore store,
  Book book,
  int index,
) async {
  try {
    final entry = await store.reviewReaderBookmark(book.id, index);
    if (entry == null || entry.total != book.count) return null;
    return entry.row;
  } on ChapterFlagsIssue catch (issue) {
    if (issue != ChapterFlagsIssue.unavailable) rethrow;
    return null;
  }
}

/// Read one local heading window for a linked comic. A source refresh that
/// changed the total must go through the ordinary catalog opening flow.
Future<ChapterInfo?> _illustratedHeading(
  ChapterWindowReader library,
  Book book,
  int index,
  bool Function() current,
) async {
  final window = await library.headingWindow(book.id, current: current);
  if (!current() || window == null || window.total != book.count) return null;
  if (index < window.first.rows.length) return window.first.rows[index];
  final start = index - index % ChapterHeadingWindow.pageSize;
  final rows = await window.page(start, current: current);
  if (!current() || index - start >= rows.length) return null;
  return rows[index - start];
}

bool _samePassageHeading(ChapterInfo row, ChapterInfo expected) =>
    row.title == expected.title &&
    row.addedAt == expected.addedAt &&
    row.uploadedAtMs == expected.uploadedAtMs;

/// Read only the pages that identify the selected passage and the chapter
/// it would replace. Only a host without a window needs the catalog fallback.
Future<ChapterInfo?> _passageHeading(
  LibraryRepository library,
  Book book,
  NotebookTarget target,
  bool Function() current, {
  ({int index, ChapterInfo heading})? active,
}) async {
  if (library is! ChapterWindowReader) return null;
  final view = await (library as ChapterWindowReader).headingWindow(
    book.id,
    current: current,
  );
  if (!current()) throw ChapterFlagsIssue.stale;
  if (view == null) return null;
  if (view.total != book.count ||
      target.index < 0 ||
      target.index >= view.total) {
    throw ChapterFlagsIssue.stale;
  }
  var start = 0;
  var rows = view.first.rows;
  Future<ChapterInfo> heading(int index) async {
    if (index < start || index >= start + rows.length) {
      start = index - index % ChapterHeadingWindow.pageSize;
      rows = await view.page(start, current: current);
    }
    if (!current() ||
        index < start ||
        index >= start + rows.length ||
        !rows[index - start].available) {
      throw ChapterFlagsIssue.stale;
    }
    return rows[index - start];
  }

  if (active != null &&
      !_samePassageHeading(await heading(active.index), active.heading)) {
    throw ChapterFlagsIssue.stale;
  }
  final row = await heading(target.index);
  if (!current() || target.title != null && target.title != row.title) {
    throw ChapterFlagsIssue.stale;
  }
  final latest = await library.headingAt(book.id, target.index);
  if (!current() ||
      latest == null ||
      !latest.available ||
      !_samePassageHeading(latest, row)) {
    throw ChapterFlagsIssue.stale;
  }
  return latest;
}

typedef _HeadingTurn = ({
  int target,
  String? expected,
  bool localOnly,
  bool following,
  NotebookTarget? focus,
});

/// Large books can show one offline chapter without holding the entire index.
/// Only consumers of the whole table of contents pay for assembling it.
extension _DirectChapter on _ReaderPageState {
  bool get _inReader =>
      mounted &&
      _visible &&
      !closing &&
      _security?.sealed != true &&
      _readerRoute?.isCurrent != false &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _retireHeadingWindow() {
    _catalogTicket = null;
    _catalogRead = null;
    _catalogForDrawer = false;
    _drawerWindow = null;
    _afterDrawerClose = null;
  }

  /// The player owns a fresh window, independent of the reader's drawer.
  /// Pass the reader guard only to the initial reads, never to the queue.
  Future<ListeningCatalog?> _listeningWindow(
    ChapterWindowReader reader,
    bool Function() current,
  ) async {
    final book = widget.book;
    final start = index;
    final view = await reader.headingWindow(book.id, current: current);
    if (!current()) throw ChapterFlagsIssue.stale;
    if (view == null) return null;
    if (view.total != book.count || start < 0 || start >= view.total) {
      throw ChapterFlagsIssue.stale;
    }
    final catalog = ListeningCatalog.window(view);
    final row = await catalog.around(start, current: current);
    if (!current() ||
        row == null ||
        !row.available ||
        row.title != _currentHeading.title ||
        row.title != original?.title) {
      throw ChapterFlagsIssue.stale;
    }
    return catalog;
  }

  Future<ChapterInfo?> _nextHeading(_HeadingTurn turn, Object ticket) async {
    final target = turn.target;
    final library = widget.library;
    final book = widget.book;
    final session = _security?.coverSession;
    final owner = _security;
    final private = widget.settings.incognito;
    final revision = generation;
    bool current() =>
        _acceptsInput &&
        revision == generation &&
        identical(ticket, _headingRequest?.ticket) &&
        identical(owner, _security) &&
        session == _security?.coverSession &&
        identical(library, widget.library) &&
        identical(book, widget.book) &&
        private == widget.settings.incognito;
    _headingRequest = (ticket: ticket, turn: turn, current: current);
    try {
      final row = await library.headingAt(book.id, target);
      if (!mounted || !current()) return null;
      if (row == null ||
          !row.available && book.sourceId == null ||
          turn.expected != null && row.title != turn.expected ||
          _singleHeading == null && row.title != _chapters[target].title) {
        notify(context, context.l10n.catalogChanged);
        return null;
      }
      // A linked chapter may have been evicted between two turns. Only an
      // explicit online turn can enter the normal guarded source flow.
      if (!row.available && turn.localOnly) {
        unawaited(_save());
        return null;
      }
      return row;
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.safeSourceReadTitle);
      }
      return null;
    }
  }

  Future<bool> _requireCatalog({bool drawerOnly = false}) {
    if (_singleHeading == null) return Future.value(true);
    if (!_inReader || drawerOnly && !_drawerOpen) return Future.value(false);
    return _catalogRead ??= _readCatalog(drawerOnly: drawerOnly);
  }

  Future<bool> _readCatalog({required bool drawerOnly}) async {
    final library = widget.library;
    final book = widget.book;
    final owner = _security;
    final session = owner?.coverSession;
    final private = widget.settings.incognito;
    final ticket = Object();
    _catalogTicket = ticket;
    _catalogForDrawer = _drawerOpen;
    bool current() =>
        _inReader &&
        identical(ticket, _catalogTicket) &&
        (!_catalogForDrawer || _drawerOpen) &&
        identical(owner, _security) &&
        owner?.coverSession == session &&
        identical(library, widget.library) &&
        identical(book, widget.book) &&
        private == widget.settings.incognito;
    try {
      // Let the caller store the in-flight read even for immediate failures.
      await Future<void>.value();
      if (!current()) return false;
      ChapterCatalog? full;
      final open = _drawerWindow;
      if (open != null) {
        full = await open.collect(current: current);
      } else if (drawerOnly && library is ChapterWindowReader) {
        final view = await (library as ChapterWindowReader).headingWindow(
          book.id,
          current: current,
        );
        if (!current()) return false;
        if (view != null && view.total > view.first.rows.length) {
          final first = view.first.rows;
          if (view.total != book.count ||
              index < 0 ||
              index >= view.total ||
              index < first.length &&
                  (first[index].title != _currentHeading.title ||
                      (!first[index].available && _onlineChapter == null))) {
            throw ChapterFlagsIssue.stale;
          }
          _catalogResult(null, null, window: view);
          // A window alone never satisfies a full-catalog consumer.
          return false;
        }
        full = view?.first;
      } else {
        full = await (library as ReviewedChapters).chapterCatalog(
          book.id,
          current: current,
        );
      }
      if (!current()) return false;
      final rows = full?.rows ?? await library.contents(book.id);
      if (!current()) return false;
      if (rows.length != book.count ||
          index >= rows.length ||
          rows[index].title != _currentHeading.title ||
          !rows[index].available && _onlineChapter == null) {
        throw ChapterFlagsIssue.stale;
      }
      _catalogResult(rows, full?.bookmarkRevision);
      return true;
    } catch (error) {
      if (mounted && current()) {
        _catalogResult(null, null);
        if (!_drawerOpen) {
          notify(
            context,
            error == ChapterFlagsIssue.stale
                ? context.l10n.catalogChanged
                : context.l10n.safeSourceReadTitle,
          );
        }
      }
      return false;
    } finally {
      if (mounted && identical(ticket, _catalogTicket)) {
        _catalogTicket = null;
        _catalogRead = null;
        _catalogForDrawer = false;
        if (_drawerOpen &&
            _singleHeading != null &&
            _drawerWindow == null &&
            !_catalogFailed) {
          _catalogResult(null, null);
        }
      }
    }
  }

  void _setBookmark(int target, bool value) {
    final row = _singleHeading;
    if (row == null) {
      marks[target] = value;
    } else {
      _singleHeading = (
        title: row.title,
        bookmarked: value,
        available: row.available,
        wasRead: row.wasRead,
        addedAt: row.addedAt,
        uploadedAtMs: row.uploadedAtMs,
      );
    }
  }

  /// Returns false only if this server predates scoped bookmark reviews.
  /// A rejected write never falls back to another operation.
  Future<bool> _markDirect(
    ReaderBookmarkStore store,
    int target,
    bool shown,
    bool Function() current,
  ) async {
    final book = widget.book;
    final heading = _singleHeading!;
    bool accept(ReaderBookmark review) {
      final row = review.row;
      if (review.total != book.count ||
          !row.available ||
          row.title != heading.title ||
          row.addedAt != heading.addedAt ||
          row.uploadedAtMs != heading.uploadedAtMs) {
        _catalogChanged = true;
        notify(context, context.l10n.readingFlowBookmarkCatalogChanged);
        return false;
      }
      _singleHeading = row;
      _bookmarkRevision = null;
      return true;
    }

    final before = await store.reviewReaderBookmark(book.id, target);
    if (!mounted || !current()) return true;
    if (before == null) {
      if (_rowBookmarkSupport == true) throw ChapterFlagsIssue.unavailable;
      _rowBookmarkSupport = false;
      return false;
    }
    _rowBookmarkSupport = _reviewSupport = true;
    if (!accept(before)) return true;
    if (_refreshBookmarks || before.row.bookmarked != shown) {
      _refreshBookmarks = false;
      notify(context, context.l10n.readingFlowBookmarksRefreshed);
      return true;
    }
    try {
      final after = await store.changeReaderBookmark(
        book.id,
        target,
        value: !shown,
        revision: before.revision,
      );
      if (mounted && current()) accept(after);
    } on ChapterFlagsIssue catch (issue) {
      if (issue != ChapterFlagsIssue.stale) rethrow;
      if (!current()) return true;
      // Refresh the icon, but require a new tap for a changed review.
      _refreshBookmarks = true;
      final fresh = await store.reviewReaderBookmark(book.id, target);
      if (!mounted || !current()) return true;
      if (fresh == null) throw ChapterFlagsIssue.unavailable;
      if (accept(fresh)) {
        _refreshBookmarks = false;
        notify(context, context.l10n.readingFlowBookmarksRefreshed);
      }
    }
    return true;
  }

  /// Older hosts use the whole-edition revision. Fetch only the page
  /// containing the tap before submitting the normal edit.
  Future<bool> _reviewCurrentBookmark(
    ChapterWindowReader reader,
    int target,
    bool shown,
    bool Function() current,
  ) async {
    final book = widget.book;
    final view = await reader.headingWindow(book.id, current: current);
    if (view != null &&
        mounted &&
        identical(book, widget.book) &&
        identical(reader, widget.library)) {
      _reviewSupport = true;
    }
    if (!current()) return false;
    ChapterInfo? row;
    if (view == null) {
      if (_reviewSupport == true) throw ChapterFlagsIssue.unavailable;
      row = await widget.library.headingAt(book.id, target);
    } else if (view.total == book.count && target < view.total) {
      if (view.first.bookmarkRevision.isEmpty) {
        throw ChapterFlagsIssue.unavailable;
      }
      final start = view.first.rows.length == view.total
          ? 0
          : target - target % ChapterHeadingWindow.pageSize;
      final page = await view.page(start, current: current);
      if (target - start < page.length) row = page[target - start];
    }
    if (!mounted || !current()) return false;
    if (row == null || !row.available || row.title != _currentHeading.title) {
      _catalogChanged = true;
      notify(context, context.l10n.readingFlowBookmarkCatalogChanged);
      return false;
    }
    final changed = _refreshBookmarks || row.bookmarked != shown;
    _refreshBookmarks = false;
    _reviewSupport = view != null;
    _bookmarkRevision = view?.first.bookmarkRevision;
    _singleHeading = row;
    if (changed) {
      notify(context, context.l10n.readingFlowBookmarksRefreshed);
    }
    return !changed;
  }

  void _selectFromDrawer(int target, [ChapterInfo? row]) {
    if (!_inReader || target == index) return;
    final owner = _security;
    final session = owner?.coverSession;
    final revision = generation;
    final private = widget.settings.incognito;
    void select() {
      if (!_acceptsInput ||
          generation != revision ||
          !identical(owner, _security) ||
          session != owner?.coverSession ||
          widget.settings.incognito != private) {
        return;
      }
      unawaited(_open(target, expectedHeading: row?.title));
    }

    // The drawer can finish closing before or after its tap callback.
    if (_drawerOpen) {
      _afterDrawerClose = select;
    } else {
      select();
    }
  }

  Widget _chapterDrawer() {
    final window = _drawerWindow;
    if (_singleHeading == null || window != null) {
      return ChapterDrawer(
        chapters: window?.first.rows ?? _chapters,
        current: index,
        marks: _editedMarks,
        window: window,
        loadAll: window == null ? null : () => _requireCatalog(),
        onSelectLoaded: window == null ? null : _selectFromDrawer,
        onSelect: window == null ? _selectFromDrawer : null,
      );
    }
    final s = context.l10n;
    return Drawer(
      width: (MediaQuery.sizeOf(context).width * .825).clamp(0.0, 420.0),
      shape: const RoundedRectangleBorder(),
      backgroundColor:
          DrawerTheme.of(context).backgroundColor ??
          Theme.of(context).colorScheme.surface,
      semanticLabel: s.content,
      child: SafeArea(
        child: Column(
          children: [
            AppBar(
              primary: false,
              leading: const CloseButton(),
              title: Text(s.content),
              centerTitle: true,
            ),
            Expanded(
              child: _catalogFailed
                  ? EmptyPanel(
                      title: s.chapters,
                      message: s.safeSourceReadTitle,
                      action: FilledButton(
                        onPressed: _retryHeadings,
                        child: Text(s.retry),
                      ),
                    )
                  : const Center(child: LoadingSpinner()),
            ),
          ],
        ),
      ),
    );
  }
}
