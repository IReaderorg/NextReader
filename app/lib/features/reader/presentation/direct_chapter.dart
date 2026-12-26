part of 'reader_page.dart';

/// Large imports can show one local chapter without holding the entire index.
/// Only consumers of the whole table of contents pay for assembling it.
extension _DirectChapter on _ReaderPageState {
  bool get _inReader =>
      mounted && _visible && !closing &&
      _security?.sealed != true && _readerRoute?.isCurrent != false &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<ChapterInfo?> _nextHeading(
    int target,
    String? expected,
    Object ticket,
  ) async {
    final library = widget.library;
    final book = widget.book;
    final session = _security?.coverSession;
    final owner = _security;
    final private = widget.settings.incognito;
    final revision = generation;
    bool current() => _acceptsInput && revision == generation &&
        identical(ticket, _headingRequest) &&
        identical(owner, _security) && session == _security?.coverSession &&
        identical(library, widget.library) && identical(book, widget.book) &&
        private == widget.settings.incognito;
    try {
      final row = await library.headingAt(book.id, target);
      if (!current()) return null;
      if (row == null || !row.available ||
          expected != null && row.title != expected ||
          _singleHeading == null && row.title != _chapters[target].title) {
        notify(context, context.l10n.catalogChanged);
        return null;
      }
      return row;
    } catch (_) {
      if (current()) notify(context, context.l10n.safeSourceReadTitle);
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
    bool current() => _inReader && identical(ticket, _catalogTicket) &&
        (!_catalogForDrawer || _drawerOpen) &&
        identical(owner, _security) && owner?.coverSession == session &&
        identical(library, widget.library) && identical(book, widget.book) &&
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
          book.id, current: current,
        );
        if (!current()) return false;
        if (view != null && view.total > view.first.rows.length) {
          final first = view.first.rows;
          if (view.total != book.count || index < 0 || index >= view.total ||
              index < first.length && (first[index].title != _currentHeading.title ||
                  !first[index].available)) {
            throw ChapterFlagsIssue.stale;
          }
          _catalogResult(null, null, window: view);
          // A window alone never satisfies a full-catalog consumer.
          return false;
        }
        full = view?.first;
      } else {
        full = await (library as ReviewedChapters).chapterCatalog(
          book.id, current: current,
        );
      }
      if (!current()) return false;
      final rows = full?.rows ?? await library.contents(book.id);
      if (!current()) return false;
      if (rows.length != book.count || index >= rows.length ||
          rows[index].title != _currentHeading.title || !rows[index].available) {
        throw ChapterFlagsIssue.stale;
      }
      _catalogResult(rows, full?.bookmarkRevision);
      return true;
    } catch (error) {
      if (current()) {
        _catalogResult(null, null);
        if (!_drawerOpen) {
          notify(context, error == ChapterFlagsIssue.stale
              ? context.l10n.catalogChanged
              : context.l10n.safeSourceReadTitle);
        }
      }
      return false;
    } finally {
      if (mounted && identical(ticket, _catalogTicket)) {
        _catalogTicket = null;
        _catalogRead = null;
        _catalogForDrawer = false;
        if (_drawerOpen && _singleHeading != null &&
            _drawerWindow == null && !_catalogFailed) {
          _catalogResult(null, null);
        }
      }
    }
  }

  void _selectFromDrawer(int target, [ChapterInfo? row]) {
    if (!_inReader || target == index) return;
    final owner = _security;
    final session = owner?.coverSession;
    final revision = generation;
    final private = widget.settings.incognito;
    void select() {
      if (!_acceptsInput || generation != revision ||
          !identical(owner, _security) || session != owner?.coverSession ||
          widget.settings.incognito != private) return;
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
          DrawerTheme.of(context).backgroundColor ?? Theme.of(context).colorScheme.surface,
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
