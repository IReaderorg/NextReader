part of 'notebook.dart';

Future<NotebookTarget?> showNotebook(
  BuildContext context, {
  required Notebook notebook,
  required int bookId,
  int? index,
  bool search = false,
}) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return null;
  final result = await Navigator.of(context).push<NotebookTarget>(
    MaterialPageRoute(
      builder: (_) => _NotebookPage(
        notebook: notebook,
        bookId: bookId,
        index: index,
        search: search,
      ),
    ),
  );
  if (!context.mounted ||
      ModalRoute.isCurrentOf(context) == false ||
      result?.bookId != bookId) {
    return null;
  }
  return result;
}

class _NotebookPage extends StatefulWidget {
  const _NotebookPage({
    required this.notebook,
    required this.bookId,
    required this.index,
    required this.search,
  });
  final Notebook notebook;
  final int bookId;
  final int? index;
  final bool search;
  @override
  State<_NotebookPage> createState() => _NotebookPageState();
}

class _NotebookPageState extends State<_NotebookPage> {
  static const _limit = 50;
  final _query = TextEditingController();
  final _filter = TextEditingController();
  final _scroll = ScrollController();
  PageStorageBucket _positions = PageStorageBucket();
  late bool _search = widget.search;
  late int? _index = widget.index;
  int _generation = 0;
  Future<void>? _activeRead;
  bool _leaving = false;
  bool _dialog = false;
  bool _deleting = false;
  bool _loading = false;
  _NoteIssue? _error;
  int _offset = 0;
  int _requestedOffset = 0;
  bool _moreNotes = false;
  List<Note> _notes = const [];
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
    _scroll.dispose();
    _query.dispose();
    _filter.dispose();
    super.dispose();
  }

  bool get _blocked => _leaving || _deleting || _dialog;
  bool get _current => mounted && !_leaving && ModalRoute.isCurrentOf(context) == true;

  void _top() {
    if (_scroll.hasClients && _scroll.offset > 0) _scroll.jumpTo(0);
  }

  void _interrupt() {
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

  void _changeMode() {
    if (_blocked) return;
    FocusScope.of(context).unfocus();
    setState(() {
      // Keep the last complete page when returning to the same scope.
      _interrupt();
      _search = !_search;
    });
    if (!_search && _notes.isEmpty) unawaited(_loadNotes(_offset));
  }

  // Only filter the bounded page already on screen. Full-book text search
  // uses the notebook scanner and keeps its own query and cursor history.
  void _filterPage() {
    final term = _filter.text.trim().toLowerCase();
    _visibleNotes = term.isEmpty
        ? _notes
        : _notes.where((note) {
            return note.note.toLowerCase().contains(term) ||
                note.quote.toLowerCase().contains(term);
          }).toList(growable: false);
  }

  void _changeScope(bool chapter) {
    if (_blocked || chapter == (_index != null)) return;
    _top();
    setState(() {
      _resetSearch();
      _positions = PageStorageBucket();
      _notes = const [];
      _visibleNotes = const [];
      _moreNotes = false;
      _offset = 0;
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
      } catch (_) {
        if (mounted && request == _generation) {
          setState(() {
            _loading = false;
            _error = failure;
          });
        }
      }
    }

    final active = _activeRead = run();
    await active;
    if (identical(_activeRead, active)) _activeRead = null;
  }

  Future<void> _loadNotes(int offset) {
    _requestedOffset = offset;
    final scope = _index;
    return _read((request) async {
      var start = offset;
      while (true) {
        final notes = await widget.notebook.notes(
          widget.bookId,
          index: scope,
          offset: start,
          limit: _limit + 1,
        );
        if (!mounted || request != _generation) return;
        // A deletion can empty the final page. If a larger change emptied
        // earlier pages too, go straight to the first instead of walking them.
        if (notes.isEmpty && start > 0) {
          start = start == offset ? (start - _limit).clamp(0, start) : 0;
          continue;
        }
        if (_offset != start) _top();
        setState(() {
          _notes = notes.take(_limit).toList(growable: false);
          _filterPage();
          _offset = start;
          _moreNotes = notes.length > _limit;
          _loading = false;
        });
        return;
      }
    }, _NoteIssue.load);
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
    _generation++;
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
    } else if (forward ? _moreNotes : _offset > 0) {
      unawaited(_loadNotes(_offset + (forward ? _limit : -_limit)));
    }
  }

  Future<void> _update(Note note) async {
    if (_blocked || _loading || !_current || _search) return;
    final request = _generation;
    _dialog = true;
    try {
      await _edit(
        context,
        widget.notebook,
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
    if (mounted && !_leaving && request == _generation) await _loadNotes(_offset);
  }

  Future<void> _delete(Note note) async {
    if (_blocked || _loading || !_current || _search) return;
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
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.delete),
            ),
          ],
        ),
      );
    } finally {
      _dialog = false;
    }
    if (confirmed != true || !_current || revision != _generation) return;
    final request = ++_generation;
    setState(() {
      _deleting = true;
      _loading = true;
    });
    try {
      await widget.notebook.deleteNote(note);
      _changed(note.bookId, note.index);
    } catch (_) {
      if (_current && request == _generation) {
        notify(context, context.l10n.noteDeleteFailed);
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
    if (mounted && !_leaving && request == _generation) await _loadNotes(_offset);
  }

  Widget _note(Note note) {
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
              child: Text(
                context.l10n.savedTranslationChapter(note.index + 1),
                style: Theme.of(context).textTheme.labelLarge,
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
              : () => _open(NotebookTarget.note(note)),
          title: Text(note.quote, maxLines: 4, overflow: TextOverflow.ellipsis),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (note.note.isNotEmpty)
                Text(note.note, maxLines: 4, overflow: TextOverflow.ellipsis),
              if (note.status != null) Text(context.l10n.noteDetached),
            ],
          ),
        ),
      ],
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
              if (!_search || query != _term || query != _query.text.trim()) {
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
    if (_loading && (_search || _notes.isEmpty)) {
      return _status(const LoadingSpinner());
    }
    final issue = _error;
    if (issue != null && issue != _NoteIssue.query) {
      return _status(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(issue.message(s), textAlign: TextAlign.center),
            TextButton(
              onPressed: () => _search
                  ? _find(cursor: _requestedCursor, back: _requestedBack)
                  : _loadNotes(_requestedOffset),
              child: Text(s.retry),
            ),
          ],
        ),
      );
    }
    final count = _search ? (_results?.hits.length ?? 0) : _visibleNotes.length;
    if (count == 0) {
      final message = !_search
          ? (_notes.isEmpty ? s.noteEmpty : s.noMatchesFound)
          : _results == null
          ? s.noteSearchHint
          : _results!.next != null
          ? s.noteMoreSearch
          : s.noMatchesFound;
      return _status(Text(message, textAlign: TextAlign.center));
    }
    return SliverList.separated(
      itemCount: count,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, i) =>
          _search ? _hit(_results!.hits[i]) : _note(_visibleNotes[i]),
    );
  }

  Widget _filters(AppStrings s) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: Space.page,
      vertical: Space.sm,
    ),
    child: Column(
      children: [
        if (widget.index != null)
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
        if (_search || _notes.isNotEmpty) ...[
          if (widget.index != null) const SizedBox(height: Space.sm),
          TextField(
            key: ValueKey(_search),
            controller: _search ? _query : _filter,
            autofocus: _search && _results == null,
            enabled: !_deleting,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: _search ? TextInputAction.search : TextInputAction.done,
            decoration: InputDecoration(
              labelText: _search ? s.search : s.languageFlowFilterNotes,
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
                valueListenable: _search ? _query : _filter,
                builder: (context, value, _) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: s.clearSearch,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          if (_search) {
                            _query.clear();
                            setState(_resetSearch);
                          } else {
                            _filter.clear();
                            setState(_filterPage);
                          }
                        },
                      ),
              ),
            ),
            onChanged: _search ? _typed : (_) => setState(_filterPage),
            onSubmitted: _search ? (_) => _find() : null,
          ),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final back = _search ? _history.isNotEmpty : _offset > 0;
    final next = _search ? _results?.next != null : _moreNotes;
    return PopScope<NotebookTarget>(
      canPop: !_deleting,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _leaving = true;
          _generation++;
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_search ? s.search : s.bookNotes),
          actions: [
            IconButton(
              tooltip: _search ? s.bookNotes : s.search,
              onPressed: _deleting ? null : _changeMode,
              icon: Icon(
                _search ? Icons.sticky_note_2_outlined : Icons.search_rounded,
              ),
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
                    bucket: _positions,
                    child: CustomScrollView(
                      key: PageStorageKey((_search, _index)),
                      controller: _scroll,
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        if (widget.index != null || _search || _notes.isNotEmpty)
                          SliverToBoxAdapter(child: _filters(s)),
                        _resultsList(),
                      ],
                    ),
                  ),
                  if (_loading && !_search && _notes.isNotEmpty)
                    const LinearProgressIndicator(),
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
                  spacing: Space.md,
                  children: [
                    if (back)
                      TextButton(
                        onPressed: () => _page(forward: false),
                        child: Text(s.optionsPrevious),
                      ),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        s.savedMediaPage(
                          _search ? _history.length + 1 : _offset ~/ _limit + 1,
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
