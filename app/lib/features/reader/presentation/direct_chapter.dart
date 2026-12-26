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

  Future<bool> _requireCatalog() {
    if (_singleHeading == null) return Future.value(true);
    if (!_inReader) return Future.value(false);
    return _catalogRead ??= _readFullCatalog();
  }

  Future<bool> _readFullCatalog() async {
    final library = widget.library;
    final book = widget.book;
    final owner = _security;
    final session = owner?.coverSession;
    final private = widget.settings.incognito;
    final ticket = Object();
    _catalogTicket = ticket;
    bool current() => _inReader && identical(ticket, _catalogTicket) &&
        identical(owner, _security) && owner?.coverSession == session &&
        identical(library, widget.library) && identical(book, widget.book) &&
        private == widget.settings.incognito;
    try {
      // Let the caller store the in-flight read even for immediate failures.
      await Future<void>.value();
      if (!current()) return false;
      final full = await (library as ReviewedChapters).chapterCatalog(
        book.id, current: current,
      );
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
        if (_drawerOpen && _singleHeading != null && !_catalogFailed) {
          _catalogResult(null, null);
        }
      }
    }
  }

  Widget _chapterDrawer() {
    if (_singleHeading == null) {
      return ChapterDrawer(
        chapters: _chapters,
        current: index,
        marks: _editedMarks,
        onSelect: (target) {
          if (target != index) unawaited(_open(target));
        },
      );
    }
    final s = context.l10n;
    return Drawer(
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
