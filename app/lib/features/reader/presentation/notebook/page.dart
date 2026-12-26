part of 'notebook.dart';

final _returnKey = Object();
typedef _SearchPage = ({SearchCursor? cursor, int seen});
typedef _RowAnchor = ({Object id, double inset});

// Only retain navigation inputs on the calling route. Results, quotes and
// editor drafts must never be restored from an older library snapshot.
typedef _NotebookReturn = ({
  _NotebookMode mode,
  int? index,
  String query,
  bool notesOnly,
  HighlightColor? color,
  int offset,
  List<_SearchPage> history,
  SearchCursor? cursor,
  double pixels,
  _RowAnchor? anchor,
});

Future<NotebookTarget?> showNotebook(
  BuildContext context, {
  required Notebook notebook,
  required int bookId,
  int? index,
  bool search = false,
}) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return null;
  final owner = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final adultLocked = security?.session.adultLocked;
  final preferences = ReadingScope.maybeOf(context);
  final private = preferences?.incognito;
  bool current() =>
      context.mounted &&
      owner?.isActive != false &&
      security?.sealed != true &&
      security?.session.adultLocked == adultLocked &&
      security?.coverSession == session &&
      preferences?.incognito == private &&
      identical(preferences, ReadingScope.maybeOf(context)) &&
      identical(security, SecurityScope.maybeOf(context));
  if (!current()) return null;
  final storage = PageStorage.maybeOf(context);
  final identity = (
    bookId,
    ObjectKey(notebook),
    ObjectKey(security),
    ObjectKey(preferences),
    session,
    adultLocked,
  );
  final canRemember = security != null && private == false;
  _NotebookReturn? resume;
  // Opening a note must not overwrite a separate full-book text search.
  final slot = (_returnKey, search);
  final saved = storage?.readState(context, identifier: slot);
  if (!canRemember) {
    storage?.writeState(context, null, identifier: (_returnKey, !search));
  }
  if (saved case (final key, final _NotebookReturn point)) {
    if (!canRemember || key != identity) {
      storage?.writeState(context, null, identifier: slot);
    } else if (search == (point.mode == _NotebookMode.text) &&
        (point.index == null || point.index == index)) {
      resume = point;
      storage?.writeState(context, null, identifier: slot);
    }
  }
  final result = await Navigator.of(context).push<NotebookTarget>(
    MaterialPageRoute(
      builder: (_) => _NotebookPage(
        notebook: notebook,
        bookId: bookId,
        index: index,
        search: search,
        current: current,
        resume: resume,
        remember: (point) {
          if (canRemember && current()) {
            storage?.writeState(
              context,
              (identity, point),
              identifier: (_returnKey, point.mode == _NotebookMode.text),
            );
          }
        },
      ),
    ),
  );
  if (!context.mounted ||
      !current() ||
      ModalRoute.isCurrentOf(context) == false ||
      result?.bookId != bookId) {
    return null;
  }
  return _resolveNotebookSelection(context, notebook, bookId, result!, current);
}

class _NotebookPage extends StatefulWidget {
  const _NotebookPage({
    required this.notebook,
    required this.bookId,
    required this.index,
    required this.search,
    required this.current,
    required this.resume,
    required this.remember,
  });
  final _NotebookReturn? resume;
  final ValueChanged<_NotebookReturn> remember;
  final bool Function() current;
  final Notebook notebook;
  final int bookId;
  final int? index;
  final bool search;
  @override
  State<_NotebookPage> createState() => _NotebookPageState();
}

enum _NotebookMode { notes, bookmarks, text }

/// Each list keeps its own last complete page across tab switches. A null
/// page still needs loading, while an empty page is a completed search.
final class _NotebookBatch<T> {
  List<T>? items;
  int offset = 0;
  int requested = 0;
  String query = '';
  bool more = false;

  void reset() {
    items = null;
    offset = 0;
    requested = 0;
    query = '';
    more = false;
  }
}

class _NotebookPageState extends State<_NotebookPage> {
  static const _limit = 50;
  final _query = TextEditingController();
  final _filter = TextEditingController();
  final _bookmarkQuery = TextEditingController();
  final _field = FocusNode();
  final _scroll = ScrollController();
  PageStorageBucket _positions = PageStorageBucket();
  final _bookmarkPositions = PageStorageBucket();
  late _NotebookMode _mode = widget.search
      ? _NotebookMode.text
      : _NotebookMode.notes;
  bool get _search => _mode == _NotebookMode.text;
  bool get _bookmarks => _mode == _NotebookMode.bookmarks;
  NotebookIndex? get _catalog => switch (widget.notebook) {
    final NotebookIndex index => index,
    _ => null,
  };
  TextEditingController get _input => _search
      ? _query
      : _bookmarks
      ? _bookmarkQuery
      : _filter;
  late int? _index = widget.index;
  int _generation = 0;
  Future<void>? _activeRead;
  Timer? _typing;
  bool _leaving = false;
  bool _dialog = false;
  bool _deleting = false;
  int? _exportRequest;
  bool _loading = false;
  bool _notesOnly = false;
  HighlightColor? _color;
  _NoteIssue? _error;
  final _notePage = _NotebookBatch<Note>();
  final _bookmarkPage = _NotebookBatch<NotebookBookmark>();
  _NotebookBatch<Object> get _batch => _bookmarks ? _bookmarkPage : _notePage;
  List<Note> get _notes => _notePage.items ?? const [];
  List<NotebookBookmark> get _chapters => _bookmarkPage.items ?? const [];
  bool get _filtered =>
      _input.text.trim().isNotEmpty ||
      (!_bookmarks && (_notesOnly || _color != null));
  List<Note> _visibleNotes = const [];
  // The return point is consumed on entry. Transfer its cursor trail without
  // copying every earlier page each time the reader opens a search hit.
  late final List<_SearchPage> _history =
      widget.resume?.mode == _NotebookMode.text
      ? widget.resume!.history
      : <_SearchPage>[];
  int _seen = 0;
  double? _returnPixels;
  _RowAnchor? _returnAnchor;
  // An edit refresh may be interrupted by a tab change or retried after
  // failure. Retain its location independently of the active tab's request.
  ({double pixels, _RowAnchor? anchor})? _noteRefresh;
  final _rowKeys = <int, GlobalKey>{};
  int _scrollIntent = 0;
  bool _editedNotes = false;
  TextResults? _results;
  SearchCursor? _currentPage;
  SearchCursor? _requestedCursor;
  bool _requestedBack = false;
  bool _requestedRestore = false;
  String _term = '';

  @override
  void initState() {
    super.initState();
    final point = widget.resume;
    if (point == null) {
      if (!_search) unawaited(_loadNotes(0));
      return;
    }
    _mode = point.mode;
    if (!_bookmarks) _index = point.index;
    _input.text = point.query;
    _returnPixels = point.pixels;
    _returnAnchor = point.anchor;
    if (_search) {
      _term = point.query;
      _seen = point.offset;
      _currentPage = point.cursor;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_current && _search && _query.text.trim() == point.query) {
          unawaited(_find(cursor: point.cursor, restoring: true));
        }
      });
    } else {
      _notesOnly = point.notesOnly;
      _color = point.color;
      _batch.offset = point.offset;
      unawaited(_loadPage(point.offset));
    }
  }

  @override
  void dispose() {
    _typing?.cancel();
    _field.dispose();
    _bookmarkQuery.dispose();
    _scroll.dispose();
    _query.dispose();
    _filter.dispose();
    super.dispose();
  }

  bool get _blocked => _leaving || _deleting || _dialog;
  bool get _current =>
      mounted &&
      !_leaving &&
      widget.current() &&
      ModalRoute.isCurrentOf(context) == true;

  bool _owns(int request) =>
      mounted && !_leaving && request == _generation && widget.current();

  bool get _canExport =>
      !_search &&
      !_blocked &&
      !_loading &&
      _exportRequest == null &&
      _error == null &&
      _batch.items?.isNotEmpty == true;

  Future<void> _export(NotebookExporter exporter) async {
    if (!_canExport || !_current || !identical(widget.notebook, exporter)) {
      return;
    }
    final preferences = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    if (preferences == null ||
        preferences.incognito ||
        security == null ||
        security.sealed) {
      return;
    }

    final bookId = widget.bookId;
    final request = _generation;
    final route = ModalRoute.of(context);
    final session = security.coverSession;
    final adultLocked = security.session.adultLocked;
    final mode = _mode;
    final bookmarks = _bookmarks;
    final query = _input.text.trim();
    final index = bookmarks ? null : _index;
    final color = bookmarks ? null : _color;
    final notesOnly = !bookmarks && _notesOnly;
    if (!_within(query, 256)) {
      notify(context, context.l10n.noteQueryLength);
      return;
    }

    // Keep approval bound to this exact list, including any privacy change
    // while the system save picker is open. A new search can proceed normally.
    var revoked = false;
    void privacyChanged() {
      if (preferences.incognito ||
          security.sealed ||
          security.session.adultLocked != adultLocked) {
        revoked = true;
      }
    }

    bool owns() =>
        !revoked &&
        _owns(request) &&
        route?.isActive == true &&
        widget.bookId == bookId &&
        identical(widget.notebook, exporter) &&
        identical(preferences, ReadingScope.maybeOf(context)) &&
        !preferences.incognito &&
        identical(security, SecurityScope.maybeOf(context)) &&
        !security.sealed &&
        security.coverSession == session &&
        _mode == mode &&
        _input.text.trim() == query &&
        (bookmarks ||
            (_index == index && _color == color && _notesOnly == notesOnly));
    bool current() => owns() && route?.isCurrent == true;

    _field.unfocus();
    preferences.addListener(privacyChanged);
    security.addListener(privacyChanged);
    try {
      final bool? markdown;
      _dialog = true;
      try {
        markdown = await _confirmNotebookExport(
          context,
          bookmarks: bookmarks,
          query: query,
          index: index,
          color: color,
          notesOnly: notesOnly,
          current: owns,
        );
      } finally {
        _dialog = false;
      }
      if (!mounted || markdown == null || !current()) return;
      setState(() => _exportRequest = request);
      final saved = await exporter.exportNotebook(
        bookId,
        markdown: markdown,
        bookmarks: bookmarks,
        query: query,
        index: index,
        color: color?.index,
        notesOnly: notesOnly,
        current: current,
      );
      if (mounted && saved && current()) {
        notify(context, context.l10n.readingFlowExportSaved);
      }
    } catch (issue) {
      if (!mounted || !current()) return;
      final s = context.l10n;
      notify(context, switch (issue) {
        NotebookExportIssue.empty => s.noMatchesFound,
        NotebookExportIssue.limit => s.readingFlowExportLimit,
        NotebookExportIssue.changed => s.readingFlowExportChanged,
        NotebookExportIssue.unsupported => s.readingFlowExportUnsupported,
        _ => s.readingFlowExportFailed,
      });
    } finally {
      revoked = true;
      security.removeListener(privacyChanged);
      preferences.removeListener(privacyChanged);
      if (mounted) setState(() => _exportRequest = null);
    }
  }

  void _cancelRestore() {
    _scrollIntent++;
    _returnPixels = null;
    _returnAnchor = null;
    if (_mode == _NotebookMode.notes) _noteRefresh = null;
  }

  void _top() {
    _cancelRestore();
    if (_scroll.positions.length == 1 && _scroll.offset > 0) _scroll.jumpTo(0);
  }

  int get _rowCount => switch (_mode) {
    _NotebookMode.notes => _visibleNotes.length,
    _NotebookMode.bookmarks => _chapters.length,
    _NotebookMode.text => _results?.hits.length ?? 0,
  };

  // Only numeric identity travels back to the caller. Never retain the row
  // itself, or use a saved ordinal as authority to open or mutate a note.
  Object _rowId(int i) {
    if (_bookmarks) return _chapters[i].index;
    if (_search) {
      final hit = _results!.hits[i];
      return (hit.index, hit.start, hit.end);
    }
    final note = _visibleNotes[i];
    return (note.id, note.index, note.start, note.end);
  }

  double? _rowTop(int i) {
    final box = _rowKeys[i]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
  }

  _RowAnchor? _anchor(int i) {
    if (_scroll.positions.length != 1 || i >= _rowCount) return null;
    final top = _rowTop(i);
    if (top == null) return null;
    return (
      id: _rowId(i),
      inset: (top - _scroll.offset).clamp(
        0.0,
        _scroll.position.viewportDimension,
      ),
    );
  }

  Future<void> _restoreList(int request) async {
    final refresh = _mode == _NotebookMode.notes ? _noteRefresh : null;
    final pixels = refresh?.pixels ?? _returnPixels;
    final anchor = refresh == null ? _returnAnchor : refresh.anchor;
    if (pixels == null) return;
    final intent = _scrollIntent;
    if (refresh != null) _noteRefresh = null;
    _returnPixels = null;
    _returnAnchor = null;
    final index = anchor == null
        ? null
        : Iterable<int>.generate(_rowCount)
              .where((i) => _rowId(i) == anchor.id)
              .firstOrNull;
    // A long expanded excerpt may have collapsed, or the type scale changed.
    // Start near the old viewport, then correct against actual lazy row bounds.
    for (var pass = 0; pass < 3; pass++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!_owns(request) ||
          !_current ||
          _blocked ||
          intent != _scrollIntent ||
          _scroll.positions.length != 1) {
        return;
      }
      final position = _scroll.position;
      if (!position.hasContentDimensions ||
          position.isScrollingNotifier.value) {
        return;
      }
      final top = index == null ? null : _rowTop(index);
      var target = pixels;
      if (top != null) {
        target =
            top - anchor!.inset.clamp(0.0, position.viewportDimension * .85);
      } else if (index != null && pass > 0) {
        // An estimate only positions the lazy list for a final measurement.
        if (pass == 2) return;
        target =
            (position.maxScrollExtent + position.viewportDimension) *
            index /
            _rowCount;
      }
      final expected = target.clamp(0.0, position.maxScrollExtent);
      if ((position.pixels - expected).abs() > .5) _scroll.jumpTo(expected);
      if (top != null || index == null) return;
    }
  }

  void _interrupt() {
    _typing?.cancel();
    _returnPixels = null;
    _returnAnchor = null;
    _generation++;
    _loading = false;
    _error = null;
  }

  void _resetSearch() {
    _interrupt();
    _history.clear();
    _seen = 0;
    _currentPage = null;
    _results = null;
    _term = '';
  }

  void _changeMode(_NotebookMode mode) {
    if (_blocked || !_current || mode == _mode) return;
    if (mode == _NotebookMode.bookmarks && _catalog == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _interrupt();
      _mode = mode;
    });
    if (!_search && _batch.items == null) unawaited(_loadPage(_batch.offset));
  }

  // Old notebook implementations expose only one bounded page at a time.
  void _filterPage() {
    final term = _filter.text.trim().toLowerCase();
    _visibleNotes = _catalog != null || term.isEmpty
        ? _notes
        : _notes
              .where((note) {
                return note.note.toLowerCase().contains(term) ||
                    note.quote.toLowerCase().contains(term);
              })
              .toList(growable: false);
  }

  void _filterChanged({bool immediate = false}) {
    if (_blocked || _search) return;
    final term = _input.text.trim();
    if (!immediate && _catalog != null && _batch.query == term) return;
    _top();
    if (_catalog == null) {
      setState(_filterPage);
      return;
    }
    setState(() {
      _interrupt();
      _batch.reset();
      _batch.query = term;
      if (!_bookmarks) _visibleNotes = const [];
      _loading = true;
    });
    if (immediate || term.isEmpty) {
      unawaited(_loadPage(0));
    } else {
      _typing = Timer(const Duration(milliseconds: 220), () {
        if (mounted && !_blocked) unawaited(_loadPage(0));
      });
    }
  }

  void _clearFilters({bool ordinaryNotes = false}) {
    if (_blocked || !_current) return;
    if (ordinaryNotes) {
      _mode = _NotebookMode.notes;
      _bookmarkQuery.clear();
      _bookmarkPage.reset();
      _positions = PageStorageBucket();
    }
    _input.clear();
    if (!_bookmarks) {
      _notesOnly = false;
      _color = null;
    }
    _filterChanged(immediate: true);
  }

  void _changeScope(bool chapter) {
    if (_blocked || !_current || _bookmarks || chapter == (_index != null)) {
      return;
    }
    _top();
    setState(() {
      _resetSearch();
      _positions = PageStorageBucket();
      _noteRefresh = null;
      _notePage.reset();
      _visibleNotes = const [];
      _index = chapter ? widget.index : null;
    });
    if (!_search) {
      unawaited(_loadNotes(0));
    } else if (_query.text.trim().isNotEmpty) {
      unawaited(_find());
    }
  }

  // A native scan cannot be aborted mid-page. Invalidate it immediately
  // and wait for that one pass before starting the latest requested read.
  Future<void> _read(
    Future<void> Function(int request) operation,
    _NoteIssue failure,
  ) async {
    final request = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    final previous = _activeRead;
    if (previous != null) {
      await previous;
      if (!_owns(request)) return;
    }
    Future<void> run() async {
      try {
        await operation(request);
      } catch (error) {
        if (_owns(request)) {
          setState(() {
            _loading = false;
            _error = error == NotebookIndexIssue.upgrade
                ? _NoteIssue.upgrade
                : failure;
          });
        }
      }
    }

    final active = _activeRead = run();
    await active;
    if (identical(_activeRead, active)) _activeRead = null;
  }

  Future<void> _loadPage(int offset) {
    if (_bookmarks) {
      final query = _bookmarkQuery.text.trim();
      return _loadBatch(
        _bookmarkPage,
        offset,
        (start) => _catalog!.findBookmarks(
          widget.bookId,
          query: query,
          offset: start,
          limit: _limit + 1,
        ),
        _NoteIssue.bookmarks,
      );
    }
    return _loadNotes(offset);
  }

  Future<void> _loadNotes(int offset) {
    final catalog = _catalog;
    final query = _filter.text.trim();
    final scope = _index;
    final color = _color?.index;
    final only = _notesOnly;
    return _loadBatch(_notePage, offset, (start) {
      if (catalog != null && (query.isNotEmpty || color != null || only)) {
        return catalog.findNotes(
          widget.bookId,
          query: query,
          index: scope,
          color: color,
          notesOnly: only,
          offset: start,
          limit: _limit + 1,
        );
      }
      // Plain pages stay usable when the server predates indexed search.
      return widget.notebook.notes(
        widget.bookId,
        index: scope,
        offset: start,
        limit: _limit + 1,
      );
    }, _NoteIssue.load);
  }

  Future<void> _loadBatch<T>(
    _NotebookBatch<T> batch,
    int offset,
    Future<List<T>> Function(int) fetch,
    _NoteIssue failure,
  ) {
    _typing?.cancel();
    if (_catalog != null && !_within(_input.text.trim(), 256)) {
      setState(() {
        _interrupt();
        _error = _NoteIssue.query;
      });
      return Future<void>.value();
    }
    batch.query = _input.text.trim();
    batch.requested = offset;
    return _read((request) async {
      var start = offset;
      while (true) {
        final page = await fetch(start);
        if (!_owns(request)) return;
        // An edit may remove the final match. Try the preceding page, then
        // the first if a larger change emptied several pages at once.
        if (page.isEmpty && start > 0) {
          start = start == offset ? (start - _limit).clamp(0, start) : 0;
          continue;
        }
        if (batch.offset != start) _top();
        setState(() {
          batch.items = page.take(_limit).toList(growable: false);
          batch.offset = start;
          batch.more = page.length > _limit;
          if (!_bookmarks) _filterPage();
          _loading = false;
        });
        unawaited(_restoreList(request));
        return;
      }
    }, failure);
  }

  void _typed(String value) {
    if (_loading || _error != null || _results != null) setState(_resetSearch);
  }

  Future<void> _find({
    SearchCursor? cursor,
    bool back = false,
    bool restoring = false,
  }) async {
    if (_blocked || !_search || _loading || !_current) return;
    final query = _query.text.trim();
    if (query.isEmpty || !_within(query, 256)) {
      setState(() {
        _resetSearch();
        _error = _NoteIssue.query;
      });
      return;
    }
    if ((cursor != null || back) && query != _term) return;
    _requestedCursor = cursor;
    _requestedBack = back;
    _requestedRestore = restoring;
    FocusScope.of(context).unfocus();
    if (!restoring) _top();
    final scope = _index;
    await _read((request) async {
      var from = cursor;
      // The native scanner bounds each pass by bytes and chapters. Skip
      // empty batches, but bound automatic continuation for very large books.
      for (var scan = 0; scan < 8; scan++) {
        final page = await widget.notebook.searchText(
          widget.bookId,
          query,
          index: scope,
          from: from,
          limit: _limit,
        );
        if (!_owns(request)) return;
        final next = page.next;
        if (next != null &&
            from != null &&
            (next.chapter < from.chapter ||
                next.chapter == from.chapter && next.offset <= from.offset)) {
          throw const FormatException();
        }
        if (page.hits.isEmpty && next != null && scan < 7) {
          from = next;
          continue;
        }
        setState(() {
          if (!restoring) {
            if (back) {
              _seen = _history.removeLast().seen;
            } else if (cursor != null) {
              _history.add((cursor: _currentPage, seen: _seen));
              _seen += _results?.hits.length ?? 0;
            } else {
              _history.clear();
              _seen = 0;
            }
          }
          _currentPage = cursor;
          _term = query;
          _results = page;
          _loading = false;
        });
        unawaited(_restoreList(request));
        return;
      }
    }, _NoteIssue.search);
  }

  void _remember({int? row}) {
    final query = _input.text.trim();
    if (_within(query, 256)) {
      widget.remember((
        mode: _mode,
        index: _bookmarks ? null : _index,
        query: query,
        notesOnly: !_bookmarks && _notesOnly,
        color: _bookmarks ? null : _color,
        offset: _search ? _seen : _batch.offset,
        history: _search ? _history : const <_SearchPage>[],
        cursor: _search ? _currentPage : null,
        pixels: _scroll.positions.length == 1 ? _scroll.offset : 0.0,
        anchor: row == null ? null : _anchor(row),
      ));
    }
  }

  void _open(NotebookTarget target, int row) {
    if (_blocked || _loading || !_current || target.bookId != widget.bookId) {
      return;
    }
    _remember(row: row);
    _leaving = true;
    _interrupt();
    Navigator.pop(context, target);
  }

  void _page({required bool forward}) {
    if (_blocked || _loading || _error != null || !_current) return;
    if (_search) {
      if (forward) {
        final next = _results?.next;
        if (next != null) unawaited(_find(cursor: next));
      } else if (_history.isNotEmpty) {
        unawaited(_find(cursor: _history.last.cursor, back: true));
      }
    } else if (forward ? _batch.more : _batch.offset > 0) {
      unawaited(_loadPage(_batch.offset + (forward ? _limit : -_limit)));
    }
  }

  void _firstPage() {
    if (_blocked || _loading || _error != null || !_current) return;
    _top();
    if (_search) {
      if (_history.isNotEmpty) unawaited(_find());
    } else if (_batch.offset > 0) {
      unawaited(_loadPage(0));
    }
  }

  Future<void> _update(Note note, int row) async {
    if (!_canEdit(note)) return;
    final anchor = _anchor(row);
    final request = _generation;
    final notebook = widget.notebook;
    final route = ModalRoute.of(context);
    // The notebook route remains active underneath the editor and its
    // confirmations. It must still own the exact row when a write starts.
    bool current() =>
        _owns(request) &&
        route?.isActive == true &&
        identical(notebook, widget.notebook) &&
        note.bookId == widget.bookId &&
        _visibleNotes.contains(note);
    _dialog = true;
    try {
      final result = await _edit(
        context,
        notebook,
        sameBook: () =>
            mounted &&
            identical(widget.notebook, notebook) &&
            widget.bookId == note.bookId &&
            widget.current(),
        current: current,
        bookId: note.bookId,
        index: note.index,
        start: note.start,
        end: note.end,
        quote: note.quote,
        prior: note,
      );
      if (result == _EditorResult.saved) _editedNotes = true;
    } finally {
      _dialog = false;
    }
    // A conflict may also have updated the stored note while editing.
    if (current()) {
      await _refreshNotes(anchor);
    }
  }

  Future<void> _refreshNotes(_RowAnchor? anchor) {
    _noteRefresh = (
      pixels: _scroll.positions.length == 1 ? _scroll.offset : 0.0,
      anchor: anchor,
    );
    // A changed or removed row must never become actionable again if the
    // read is cancelled. A null batch makes re-entry reload the same offset.
    _notePage.items = null;
    _notePage.more = false;
    _visibleNotes = const [];
    return _loadNotes(_notePage.offset);
  }

  // Both the list and the confirmation are independent routes. Hide their
  // contents synchronously on revocation and dismiss only the affected route.
  Widget _expired(BuildContext context) {
    final route = ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    return const SizedBox.shrink();
  }

  Future<void> _delete(Note note, int row) async {
    if (!_canEdit(note)) return;
    final anchor = _anchor(row);
    final revision = _generation;
    var changed = false;
    void observe() {
      final change = _changes.value;
      if (change.bookId == note.bookId && change.noteId == note.id) {
        changed = true;
      }
    }

    _changes.addListener(observe);
    _dialog = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) {
          SecurityScope.maybeOf(context);
          ReadingScope.maybeOf(context);
          if (!_owns(revision)) return _expired(context);
          return AlertDialog(
            title: Text(context.l10n.noteDelete),
            scrollable: true,
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(note.quote, maxLines: 5, overflow: TextOverflow.ellipsis),
                if (note.note.isNotEmpty) ...[
                  const SizedBox(height: Space.md),
                  Text(note.note, maxLines: 5, overflow: TextOverflow.ellipsis),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  if (ModalRoute.isCurrentOf(context) == true) {
                    Navigator.pop(context, false);
                  }
                },
                child: Text(context.l10n.cancel),
              ),
              FilledButton(
                onPressed: () {
                  if (ModalRoute.isCurrentOf(context) == true) {
                    Navigator.pop(context, true);
                  }
                },
                child: Text(context.l10n.delete),
              ),
            ],
          );
        },
      );
    } finally {
      _changes.removeListener(observe);
      _dialog = false;
    }
    if (!mounted || !_canEdit(note) || revision != _generation) return;
    if (changed) {
      if (confirmed == true) notify(context, context.l10n.noteDeleteFailed);
      await _refreshNotes(anchor);
      return;
    }
    if (confirmed != true) return;
    final request = ++_generation;
    setState(() {
      _deleting = true;
      _loading = true;
    });
    try {
      await widget.notebook.deleteNote(note);
      _editedNotes = true;
      _changed(note);
    } catch (_) {
      if (mounted && _current && request == _generation) {
        notify(context, context.l10n.noteDeleteFailed);
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
    if (_owns(request)) {
      await _refreshNotes(anchor);
    }
  }

  bool _canEdit(Note note) =>
      !_blocked &&
      !_loading &&
      _current &&
      note.bookId == widget.bookId &&
      (_index == null || note.index == _index) &&
      _mode == _NotebookMode.notes &&
      _visibleNotes.contains(note);

  Widget _note(Note note, int row) {
    final s = context.l10n;
    final request = _generation;
    bool stillVisible() => _owns(request) && _canEdit(note);
    final hasNote = note.note.trim().isNotEmpty;
    final color = HighlightColor
        .values[note.color.clamp(0, HighlightColor.values.length - 1)];
    return Column(
      key: ValueKey(note.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const SizedBox(width: Space.lg),
            Semantics(
              container: true,
              label: color.label(context.l10n),
              child: Icon(Icons.circle, size: Space.lg, color: color.color),
            ),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Wrap(
                spacing: Space.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    s.savedTranslationChapter(note.index + 1),
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  if (note.start >= 0 && note.status == null)
                    Text(
                      s.readingFlowPassageStart(note.start + 1),
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                  Text(
                    hasNote ? s.readingFlowNote : s.readingFlowHighlight,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.l10n.edit,
              onPressed: _loading
                  ? null
                  : () {
                      if (stillVisible()) _update(note, row);
                    },
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: context.l10n.delete,
              onPressed: _loading
                  ? null
                  : () {
                      if (stillVisible()) _delete(note, row);
                    },
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ],
        ),
        ListTile(
          onTap: _loading || note.status != null
              ? null
              : () {
                  if (stillVisible()) _open(NotebookTarget.note(note), row);
                },
          trailing: note.status == null
              ? const Icon(Icons.chevron_right_rounded)
              : null,
          title: _ResultPreview(note.quote),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (hasNote) _ResultPreview(note.note, note: true),
              if (note.status != null) Text(context.l10n.noteDetached),
            ],
          ),
        ),
      ],
    );
  }

  Widget _bookmark(NotebookBookmark chapter, int row) {
    final s = context.l10n;
    final request = _generation;
    final hasTitle = chapter.title.trim().isNotEmpty;
    final number = s.savedTranslationChapter(chapter.index + 1);
    return ListTile(
      key: ValueKey(chapter.index),
      leading: const Icon(Icons.bookmark_rounded),
      title: MetadataLabel(hasTitle ? chapter.title : number, maxLines: 2),
      subtitle: Wrap(
        spacing: Space.md,
        runSpacing: Space.xs,
        children: [
          if (hasTitle) Text(number),
          Text(chapter.wasRead ? s.read : s.unread),
          if (!chapter.available) Text(s.noteBookmarkOnline),
        ],
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: _loading
          ? null
          : () {
              if (_owns(request) && _bookmarks && _chapters.contains(chapter)) {
                _open(
                  NotebookTarget.bookmark(
                    widget.bookId,
                    chapter.index,
                    title: chapter.title,
                  ),
                  row,
                );
              }
            },
    );
  }

  Widget _hit(TextHit hit, int row) {
    final query = _term;
    final request = _generation;
    final s = context.l10n;
    final hasTitle = hit.title.trim().isNotEmpty;
    final number = s.savedTranslationChapter(hit.index + 1);
    return ListTile(
      key: ValueKey((hit.index, hit.start, hit.end)),
      title: MetadataLabel(hasTitle ? hit.title : number, maxLines: 2),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DefaultTextStyle.merge(
            style: Theme.of(context).textTheme.labelMedium,
            child: Wrap(
              spacing: Space.md,
              children: [
                if (hasTitle) Text(number),
                if (hit.start >= 0)
                  Text(s.readingFlowPassageStart(hit.start + 1)),
              ],
            ),
          ),
          _ResultPreview(hit.excerpt, lines: 5),
        ],
      ),
      onTap: _loading
          ? null
          : () {
              if (!_owns(request) ||
                  !_search ||
                  query != _term ||
                  query != _query.text.trim() ||
                  _results?.hits.contains(hit) != true ||
                  (_index != null && hit.index != _index)) {
                return;
              }
              _open(NotebookTarget.search(widget.bookId, hit, query), row);
            },
    );
  }

  Widget _status(Widget child) => SliverFillRemaining(
    hasScrollBody: false,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.page),
        child: Semantics(liveRegion: true, child: child),
      ),
    ),
  );

  Widget? _resultSummary(AppStrings s) {
    if ((_loading && _search) || _error != null) return null;
    // Older adapters only filter the loaded page. Its local matches have
    // no reliable whole-book ordinal or continuation count.
    if (!_search && _catalog == null && _filtered) return null;
    final count = _search
        ? _results?.hits.length ?? 0
        : _batch.items?.length ?? 0;
    if (count == 0) return null;
    final start = _search ? _seen : _batch.offset;
    final cursor = _search ? _results?.next : null;
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          Space.page,
          0,
          Space.page,
          Space.sm,
        ),
        child: Semantics(
          liveRegion: true,
          child: DefaultTextStyle(
            style: Theme.of(context).textTheme.labelMedium!.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            child: Wrap(
              spacing: Space.md,
              runSpacing: Space.xs,
              children: [
                Text(s.readingFlowResultRange(start + 1, start + count)),
                if (cursor != null)
                  Text(s.readingFlowScanFrom(cursor.chapter + 1))
                else if (!_search && _batch.more)
                  Text(s.readingFlowMoreResults),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _resultsList() {
    final s = context.l10n;
    if (_loading && (_search || _batch.items == null)) {
      return _status(const LoadingSpinner());
    }
    final issue = _error;
    if (issue != null && issue != _NoteIssue.query) {
      return _status(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(issue.message(s), textAlign: TextAlign.center),
            if (issue == _NoteIssue.upgrade)
              TextButton(
                onPressed: () => _clearFilters(ordinaryNotes: true),
                child: Text(s.clearFilters),
              )
            else
              TextButton(
                onPressed: () => _search
                    ? _find(
                        cursor: _requestedCursor,
                        back: _requestedBack,
                        restoring: _requestedRestore,
                      )
                    : _loadPage(_batch.requested),
                child: Text(s.retry),
              ),
          ],
        ),
      );
    }
    if (issue == _NoteIssue.query) return const SliverToBoxAdapter();
    final entries = _visibleNotes;
    final chapters = _chapters;
    final hits = _results?.hits ?? const <TextHit>[];
    final mode = _mode;
    final count = _rowCount;
    if (count == 0) {
      final message = switch (mode) {
        _NotebookMode.notes when !_filtered => s.noteEmpty,
        _NotebookMode.bookmarks when !_filtered => s.noteBookmarkEmpty,
        _NotebookMode.text when _results == null => s.noteSearchHint,
        _NotebookMode.text when _results?.next != null => s.readingFlowScanFrom(
          _results!.next!.chapter + 1,
        ),
        _NotebookMode.text when _seen > 0 => s.readingFlowNoMoreHits,
        _ => s.noMatchesFound,
      };
      return _status(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            if (!_search && _filtered)
              TextButton(onPressed: _clearFilters, child: Text(s.clearFilters)),
            if (!_bookmarks && _index != null && (!_search || _results != null))
              TextButton.icon(
                onPressed: () => _changeScope(false),
                icon: const Icon(Icons.menu_book_rounded),
                label: Text(s.noteWholeBook),
              ),
          ],
        ),
      );
    }
    return SliverList.separated(
      itemCount: count,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, i) => KeyedSubtree(
        key: _rowKeys.putIfAbsent(i, () => GlobalKey()),
        child: switch (mode) {
          _NotebookMode.notes => _note(entries[i], i),
          _NotebookMode.bookmarks => _bookmark(chapters[i], i),
          _NotebookMode.text => _hit(hits[i], i),
        },
      ),
    );
  }

  Widget _colorMenu(AppStrings s) => PopupMenuButton<int>(
    tooltip: s.noteIndexColor,
    initialValue: _color?.index ?? -1,
    enabled: !_deleting,
    onSelected: (index) {
      if (!_current || _blocked || _mode != _NotebookMode.notes) return;
      final color = index < 0 ? null : HighlightColor.values[index];
      if (_color == color) return;
      _color = color;
      _filterChanged(immediate: true);
    },
    itemBuilder: (_) => [
      CheckedPopupMenuItem(
        value: -1,
        checked: _color == null,
        child: Text(s.all),
      ),
      for (final color in HighlightColor.values)
        CheckedPopupMenuItem(
          value: color.index,
          checked: color == _color,
          child: Row(
            children: [
              Icon(Icons.circle, color: color.color, size: Space.lg),
              const SizedBox(width: Space.sm),
              Flexible(child: Text(color.label(s))),
            ],
          ),
        ),
    ],
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: Space.target),
      child: Chip(
        avatar: _color == null
            ? const Icon(Icons.palette_outlined, size: Space.page)
            : Icon(Icons.circle, color: _color!.color, size: Space.lg),
        label: Text(_color?.label(s) ?? s.noteIndexColor),
      ),
    ),
  );

  void _focusInput() {
    if (!_current || _blocked) return;
    _top();
    _field.requestFocus();
  }

  void _clearQuery() {
    if (_blocked) return;
    _input.clear();
    if (_search) {
      setState(_resetSearch);
    } else {
      _filterChanged(immediate: true);
    }
  }

  Widget _filters(AppStrings s) {
    final indexed = _catalog != null;
    final label = switch (_mode) {
      _NotebookMode.bookmarks => s.searchChapters,
      _NotebookMode.text => s.search,
      _NotebookMode.notes =>
        indexed ? s.noteIndexQuery : s.languageFlowFilterNotes,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.page,
        vertical: Space.sm,
      ),
      child: Column(
        children: [
          if (widget.index != null && !_bookmarks) ...[
            Wrap(
              spacing: Space.sm,
              alignment: WrapAlignment.center,
              children: [
                for (final chapter in [true, false])
                  ChoiceChip(
                    label: Text(chapter ? s.noteThisChapter : s.noteWholeBook),
                    selected: chapter == (_index != null),
                    onSelected: _deleting ? null : (_) => _changeScope(chapter),
                  ),
              ],
            ),
            const SizedBox(height: Space.sm),
          ],
          TextField(
            key: ValueKey(_mode),
            focusNode: _field,
            controller: _input,
            autofocus: _search && _results == null && _returnPixels == null,
            enabled: !_deleting,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: _search || indexed
                ? TextInputAction.search
                : TextInputAction.done,
            decoration: InputDecoration(
              labelText: label,
              errorText: _error == _NoteIssue.query ? s.noteQueryLength : null,
              errorMaxLines: 4,
              prefixIcon: _search
                  ? IconButton(
                      tooltip: s.search,
                      onPressed: _loading ? null : _find,
                      icon: const Icon(Icons.search_rounded),
                    )
                  : const Icon(Icons.filter_list_rounded),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _input,
                builder: (context, value, _) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: s.clearSearch,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: _deleting ? null : _clearQuery,
                      ),
              ),
            ),
            onChanged: _search ? _typed : (_) => _filterChanged(),
            onSubmitted: (_) {
              if (_search) {
                unawaited(_find());
              } else {
                _field.unfocus();
                if (_typing?.isActive == true) _filterChanged(immediate: true);
              }
            },
          ),
          if (_mode == _NotebookMode.notes && indexed) ...[
            const SizedBox(height: Space.xs),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Space.sm,
              children: [
                FilterChip(
                  label: Text(s.noteIndexNotesOnly),
                  selected: _notesOnly,
                  onSelected: _deleting
                      ? null
                      : (enabled) {
                          _notesOnly = enabled;
                          _filterChanged(immediate: true);
                        },
                ),
                _colorMenu(s),
                if (_notesOnly || _color != null)
                  IconButton(
                    tooltip: s.clearFilters,
                    onPressed: _deleting ? null : _clearFilters,
                    icon: const Icon(Icons.filter_alt_off_rounded),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final preferences = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    if (!widget.current()) return _expired(context);
    final showExport =
        !_search &&
        preferences?.incognito == false &&
        security?.sealed == false;
    final back = _search ? _history.isNotEmpty : _batch.offset > 0;
    final next = _search ? _results?.next != null : _batch.more;
    final page = _search ? _history.length + 1 : _batch.offset ~/ _limit + 1;
    final title = switch (_mode) {
      _NotebookMode.notes => s.bookNotes,
      _NotebookMode.bookmarks => s.bookmarks,
      _NotebookMode.text => s.search,
    };
    return PopScope<NotebookTarget>(
      canPop: !_deleting,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          // Back after editing should reopen the same filtered list, without
          // returning a passage or implicitly navigating the reader.
          if (_editedNotes &&
              _mode == _NotebookMode.notes &&
              !_blocked &&
              !_loading &&
              _error == null &&
              _visibleNotes.isNotEmpty) {
            _remember();
          }
          _leaving = true;
          _interrupt();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(title, overflow: TextOverflow.ellipsis),
          actions: [
            if (widget.notebook case final NotebookExporter exporter
                when showExport)
              IconButton(
                tooltip: s.readingFlowExportNotebook,
                onPressed: _canExport ? () => _export(exporter) : null,
                icon: _exportRequest == _generation
                    ? const SizedBox.square(
                        dimension: Space.lg,
                        child: LoadingSpinner(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_download_outlined),
              ),
            if (_mode != _NotebookMode.notes)
              IconButton(
                tooltip: s.bookNotes,
                onPressed: _deleting
                    ? null
                    : () => _changeMode(_NotebookMode.notes),
                icon: const Icon(Icons.sticky_note_2_outlined),
              ),
            if (!_bookmarks && _catalog != null)
              IconButton(
                tooltip: s.bookmarks,
                onPressed: _deleting
                    ? null
                    : () => _changeMode(_NotebookMode.bookmarks),
                icon: const Icon(Icons.bookmarks_outlined),
              ),
            if (!_search)
              IconButton(
                tooltip: s.search,
                onPressed: _deleting
                    ? null
                    : () => _changeMode(_NotebookMode.text),
                icon: const Icon(Icons.search_rounded),
              ),
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Space.rail),
              child: Stack(
                children: [
                  PageStorage(
                    bucket: _bookmarks ? _bookmarkPositions : _positions,
                    child: NotificationListener<UserScrollNotification>(
                      onNotification: (event) {
                        if (event.depth == 0) _cancelRestore();
                        return false;
                      },
                      child: CallbackShortcuts(
                        bindings: {
                          const SingleActivator(
                            LogicalKeyboardKey.keyF,
                            control: true,
                          ): _focusInput,
                          const SingleActivator(
                            LogicalKeyboardKey.keyF,
                            meta: true,
                          ): _focusInput,
                          if (back) ...{
                            const SingleActivator(
                              LogicalKeyboardKey.home,
                              alt: true,
                            ): _firstPage,
                            const SingleActivator(
                              LogicalKeyboardKey.pageUp,
                              alt: true,
                            ): () =>
                                _page(forward: false),
                          },
                          if (next)
                            const SingleActivator(
                              LogicalKeyboardKey.pageDown,
                              alt: true,
                            ): () =>
                                _page(forward: true),
                        },
                        child: Focus(
                          autofocus: !_search,
                          skipTraversal: true,
                          child: CustomScrollView(
                            key: PageStorageKey((
                              _mode,
                              _bookmarks ? null : _index,
                            )),
                            controller: _scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            slivers: [
                              SliverToBoxAdapter(child: _filters(s)),
                              ?_resultSummary(s),
                              _resultsList(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_loading && !_search && _batch.items != null)
                    const LoadingBar(),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: _loading || _error != null || !(back || next)
            ? null
            : SafeArea(
                top: false,
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: Space.xs,
                  children: [
                    if (page > 2)
                      IconButton(
                        tooltip: s.readingFlowFirstPage,
                        onPressed: _firstPage,
                        icon: const Icon(Icons.first_page_rounded),
                      ),
                    if (back)
                      TextButton(
                        onPressed: () => _page(forward: false),
                        child: Text(s.optionsPrevious),
                      ),
                    Tooltip(
                      message: s.activityBackToTop,
                      child: Semantics(
                        liveRegion: true,
                        child: TextButton.icon(
                          onPressed: _top,
                          icon: const Icon(Icons.vertical_align_top_rounded),
                          label: Text(s.savedMediaPage(page)),
                        ),
                      ),
                    ),
                    if (next)
                      TextButton(
                        onPressed: () => _page(forward: true),
                        child: Text(
                          _search ? s.readingFlowContinueSearch : s.next,
                        ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
