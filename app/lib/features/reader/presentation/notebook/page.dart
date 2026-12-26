part of 'notebook.dart';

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
  bool current() =>
      context.mounted &&
      owner?.isActive != false &&
      security?.sealed != true &&
      security?.coverSession == session &&
      identical(security, SecurityScope.maybeOf(context));
  if (!current()) return null;
  final result = await Navigator.of(context).push<NotebookTarget>(
    MaterialPageRoute(
      builder: (_) => _NotebookPage(
        notebook: notebook,
        bookId: bookId,
        index: index,
        search: search,
        current: current,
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
  });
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
  late _NotebookMode _mode =
      widget.search ? _NotebookMode.text : _NotebookMode.notes;
  bool get _search => _mode == _NotebookMode.text;
  bool get _bookmarks => _mode == _NotebookMode.bookmarks;
  NotebookIndex? get _catalog => switch (widget.notebook) {
    final NotebookIndex index => index,
    _ => null,
  };
  TextEditingController get _input =>
      _search ? _query : _bookmarks ? _bookmarkQuery : _filter;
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
  bool get _filtered => _input.text.trim().isNotEmpty ||
      (!_bookmarks && (_notesOnly || _color != null));
  List<Note> _visibleNotes = const [];
  final _history = <SearchCursor?>[];
  TextResults? _results;
  SearchCursor? _currentPage;
  SearchCursor? _requestedCursor;
  bool _requestedBack = false;
  String _term = '';

  @override
  void initState() {
    super.initState();
    if (!_search) unawaited(_loadNotes(0));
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
      mounted && !_leaving && widget.current() && ModalRoute.isCurrentOf(context) == true;

  bool _owns(int request) =>
      mounted && !_leaving && request == _generation && widget.current();

  bool get _canExport => !_search && !_blocked && !_loading &&
      _exportRequest == null && _error == null && _batch.items?.isNotEmpty == true;

  Future<void> _export(NotebookExporter exporter) async {
    if (!_canExport || !_current || !identical(widget.notebook, exporter)) return;
    final preferences = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    if (preferences == null || preferences.incognito ||
        security == null || security.sealed) return;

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
      if (preferences.incognito || security.sealed ||
          security.session.adultLocked != adultLocked) revoked = true;
    }
    bool owns() =>
        !revoked && _owns(request) && route?.isActive == true &&
        widget.bookId == bookId && identical(widget.notebook, exporter) &&
        identical(preferences, ReadingScope.maybeOf(context)) &&
        !preferences.incognito &&
        identical(security, SecurityScope.maybeOf(context)) &&
        !security.sealed && security.coverSession == session &&
        _mode == mode && _input.text.trim() == query &&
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

  void _top() {
    if (_scroll.positions.length == 1 && _scroll.offset > 0) _scroll.jumpTo(0);
  }

  void _interrupt() {
    _typing?.cancel();
    _generation++;
    _loading = false;
    _error = null;
  }

  void _resetSearch() {
    _interrupt();
    _history.clear();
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
        : _notes.where((note) {
            return note.note.toLowerCase().contains(term) ||
                note.quote.toLowerCase().contains(term);
          }).toList(growable: false);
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
    if (_blocked || !_current || _bookmarks || chapter == (_index != null)) return;
    _top();
    setState(() {
      _resetSearch();
      _positions = PageStorageBucket();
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
      if (!mounted || request != _generation) return;
    }
    Future<void> run() async {
      try {
        await operation(request);
      } catch (error) {
        if (mounted && request == _generation) {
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
    return _loadBatch(
      _notePage,
      offset,
      (start) {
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
      },
      _NoteIssue.load,
    );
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
        if (!mounted || request != _generation) return;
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
        return;
      }
    }, failure);
  }

  void _typed(String value) {
    if (_loading || _error != null || _results != null) setState(_resetSearch);
  }

  Future<void> _find({SearchCursor? cursor, bool back = false}) async {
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
    FocusScope.of(context).unfocus();
    _top();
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
        if (!mounted || request != _generation) return;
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
          if (back) {
            _history.removeLast();
          } else if (cursor != null) {
            _history.add(_currentPage);
          } else {
            _history.clear();
          }
          _currentPage = cursor;
          _term = query;
          _results = page;
          _loading = false;
        });
        return;
      }
    }, _NoteIssue.search);
  }

  void _open(NotebookTarget target) {
    if (_blocked || _loading || !_current || target.bookId != widget.bookId) {
      return;
    }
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
        unawaited(_find(cursor: _history.last, back: true));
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

  Future<void> _update(Note note) async {
    if (!_canEdit(note)) return;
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
      await _edit(
        context,
        notebook,
        current: current,
        bookId: note.bookId,
        index: note.index,
        start: note.start,
        end: note.end,
        quote: note.quote,
        prior: note,
      );
    } finally {
      _dialog = false;
    }
    // A conflict may also have updated the stored note while editing.
    if (current()) {
      await _loadNotes(_notePage.offset);
    }
  }

  Future<void> _delete(Note note) async {
    if (!_canEdit(note)) return;
    final revision = _generation;
    _dialog = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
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
        ),
      );
    } finally {
      _dialog = false;
    }
    if (confirmed != true || !_canEdit(note) || revision != _generation) return;
    final request = ++_generation;
    setState(() {
      _deleting = true;
      _loading = true;
    });
    try {
      await widget.notebook.deleteNote(note);
      _changed(note);
    } catch (_) {
      if (_current && request == _generation) {
        notify(context, context.l10n.noteDeleteFailed);
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
    if (_owns(request)) {
      await _loadNotes(_notePage.offset);
    }
  }

  bool _canEdit(Note note) =>
      !_blocked && !_loading && _current &&
      note.bookId == widget.bookId && (_index == null || note.index == _index) &&
      _mode == _NotebookMode.notes && _visibleNotes.contains(note);

  Widget _note(Note note) {
    final s = context.l10n;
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
              onPressed: _loading ? null : () => _update(note),
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: context.l10n.delete,
              onPressed: _loading ? null : () => _delete(note),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ],
        ),
        ListTile(
          onTap: _loading || note.status != null
              ? null
              : () {
                  if (_canEdit(note)) _open(NotebookTarget.note(note));
                },
          trailing: note.status == null
              ? const Icon(Icons.chevron_right_rounded)
              : null,
          title: Text(
            note.quote,
            textDirection: context.labelDirection(note.quote),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (hasNote)
                Text(
                  note.note,
                  textDirection: context.labelDirection(note.note),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
              if (note.status != null) Text(context.l10n.noteDetached),
            ],
          ),
        ),
      ],
    );
  }

  Widget _bookmark(NotebookBookmark chapter) {
    final s = context.l10n;
    return ListTile(
      key: ValueKey(chapter.index),
      leading: const Icon(Icons.bookmark_rounded),
      title: MetadataLabel(
        chapter.title.trim().isEmpty
            ? s.savedTranslationChapter(chapter.index + 1)
            : chapter.title,
        maxLines: 2,
      ),
      subtitle: Wrap(
        spacing: Space.md,
        runSpacing: Space.xs,
        children: [
          if (chapter.title.trim().isNotEmpty)
            Text(s.savedTranslationChapter(chapter.index + 1)),
          Text(chapter.wasRead ? s.read : s.unread),
          if (!chapter.available) Text(s.noteBookmarkOnline),
        ],
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: _loading
          ? null
          : () {
              if (_bookmarks && _chapters.contains(chapter)) {
                _open(NotebookTarget.bookmark(
                  widget.bookId,
                  chapter.index,
                  title: chapter.title,
                ));
              }
            },
    );
  }

  Widget _hit(TextHit hit) {
    final query = _term;
    return ListTile(
      key: ValueKey((hit.index, hit.start, hit.end)),
      title: MetadataLabel(hit.title, maxLines: 2),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.savedTranslationChapter(hit.index + 1),
            style: Theme.of(context).textTheme.labelMedium,
          ),
          Text(hit.excerpt, maxLines: 5, overflow: TextOverflow.ellipsis),
        ],
      ),
      onTap: _loading
          ? null
          : () {
              if (!_search || query != _term || query != _query.text.trim() ||
                  _results?.hits.contains(hit) != true ||
                  (_index != null && hit.index != _index)) {
                return;
              }
              _open(NotebookTarget.search(widget.bookId, hit, query));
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
                    ? _find(cursor: _requestedCursor, back: _requestedBack)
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
    final count = switch (mode) {
      _NotebookMode.notes => entries.length,
      _NotebookMode.bookmarks => chapters.length,
      _NotebookMode.text => hits.length,
    };
    if (count == 0) {
      final message = switch (mode) {
        _NotebookMode.notes when !_filtered => s.noteEmpty,
        _NotebookMode.bookmarks when !_filtered => s.noteBookmarkEmpty,
        _NotebookMode.text when _results == null => s.noteSearchHint,
        _NotebookMode.text when _results?.next != null => s.noteMoreSearch,
        _ => s.noMatchesFound,
      };
      return _status(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            if (!_search && _filtered)
              TextButton(
                onPressed: _clearFilters,
                child: Text(s.clearFilters),
              ),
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
      itemBuilder: (_, i) => switch (mode) {
        _NotebookMode.notes => _note(entries[i]),
        _NotebookMode.bookmarks => _bookmark(chapters[i]),
        _NotebookMode.text => _hit(hits[i]),
      },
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
            autofocus: _search && _results == null,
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
    final showExport = !_search &&
        ReadingScope.maybeOf(context)?.incognito == false &&
        SecurityScope.maybeOf(context)?.sealed == false && widget.current();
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
          _leaving = true;
          _interrupt();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(title, overflow: TextOverflow.ellipsis),
          actions: [
            if (widget.notebook case final NotebookExporter exporter when showExport)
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
                    child: CallbackShortcuts(
                      bindings: {
                        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                            _focusInput,
                        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                            _focusInput,
                        if (back) ...{
                          const SingleActivator(LogicalKeyboardKey.home, alt: true):
                              _firstPage,
                          const SingleActivator(LogicalKeyboardKey.pageUp, alt: true):
                              () => _page(forward: false),
                        },
                        if (next)
                          const SingleActivator(LogicalKeyboardKey.pageDown, alt: true):
                              () => _page(forward: true),
                      },
                      child: Focus(
                        autofocus: !_search,
                        skipTraversal: true,
                        child: CustomScrollView(
                          key: PageStorageKey((_mode, _bookmarks ? null : _index)),
                          controller: _scroll,
                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [
                            SliverToBoxAdapter(child: _filters(s)),
                            _resultsList(),
                          ],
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
                        child: Text(s.next),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
