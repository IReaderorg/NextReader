part of 'notebook.dart';

Future<NotebookTarget?> showNotebook(
  BuildContext context, {
  required Notebook notebook,
  required int bookId,
  int? index,
  bool search = false,
}) => Navigator.of(context).push<NotebookTarget>(
  MaterialPageRoute(
    builder: (_) => _NotebookPage(
      notebook: notebook,
      bookId: bookId,
      index: index,
      search: search,
    ),
  ),
);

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
  late bool _search = widget.search;
  late int? _index = widget.index;
  int _generation = 0;
  bool _loading = false;
  String? _error;
  int _offset = 0;
  bool _moreNotes = false;
  List<Note> _notes = const [];
  final _history = <SearchCursor?>[];
  TextResults? _results;
  SearchCursor? _current;
  String _term = '';

  @override
  void initState() {
    super.initState();
    if (!_search) unawaited(_loadNotes(0));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _reset() {
    _generation++;
    _loading = false;
    _error = null;
    _history.clear();
    _current = null;
    _results = null;
    _notes = const [];
    _moreNotes = false;
    _offset = 0;
    _term = '';
  }

  void _changeMode() {
    setState(() {
      _reset();
      _search = !_search;
    });
    if (!_search) unawaited(_loadNotes(0));
  }

  void _changeScope(bool chapter) {
    setState(() {
      _reset();
      _index = chapter ? widget.index : null;
    });
    if (!_search) {
      unawaited(_loadNotes(0));
    } else if (_query.text.trim().isNotEmpty) {
      unawaited(_find());
    }
  }

  Future<void> _loadNotes(int offset) async {
    final request = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final notes = await widget.notebook.notes(
        widget.bookId,
        index: _index,
        offset: offset,
        limit: _limit + 1,
      );
      if (!mounted || request != _generation) return;
      if (notes.isEmpty && offset > 0) {
        await _loadNotes(offset - _limit);
        return;
      }
      setState(() {
        _notes = notes.take(_limit).toList();
        _offset = offset;
        _moreNotes = notes.length > _limit;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || request != _generation) return;
      setState(() {
        _loading = false;
        _error = 'Could not load notes. Try again.';
      });
    }
  }

  Future<void> _find({SearchCursor? cursor, bool back = false}) async {
    final query = _query.text.trim();
    if (query.isEmpty || !_within(query, 256)) {
      setState(() => _error = 'Enter a word or phrase of up to 256 bytes.');
      return;
    }
    final request = ++_generation;
    final scope = _index;
    setState(() {
      _loading = true;
      _error = null;
    });
    var from = cursor;
    try {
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
            _history.add(_current);
          } else {
            _history.clear();
          }
          _current = cursor;
          _term = query;
          _results = page;
          _loading = false;
        });
        return;
      }
    } catch (_) {
      if (!mounted || request != _generation) return;
      setState(() {
        _loading = false;
        _error = 'The text may have changed. Search again from the beginning.';
      });
    }
  }

  Future<void> _update(Note note) async {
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
    if (mounted) await _loadNotes(_offset);
  }

  Future<void> _delete(Note note) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this highlight?'),
        scrollable: true,
        content: Text(note.quote, maxLines: 5, overflow: TextOverflow.ellipsis),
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
    if (confirmed != true || !mounted) return;
    final request = ++_generation;
    setState(() => _loading = true);
    try {
      await widget.notebook.deleteNote(note);
      _changed(note.bookId, note.index);
    } catch (_) {
      if (mounted && request == _generation) {
        notify(
          context,
          'This note could not be deleted. Review the latest version and try again.',
        );
      }
    }
    if (mounted && request == _generation) await _loadNotes(_offset);
  }

  Widget _note(Note note) {
    final color =
        highlightColors[note.color.clamp(0, highlightColors.length - 1)].color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const SizedBox(width: Space.lg),
            Icon(Icons.circle, size: Space.lg, color: color),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Text(
                '${context.l10n.chapter} ${note.index + 1}',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            IconButton(
              tooltip: context.l10n.edit,
              onPressed: () => _update(note),
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              tooltip: context.l10n.delete,
              onPressed: () => _delete(note),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ],
        ),
        ListTile(
          onTap: note.status != null
              ? null
              : () => Navigator.pop(context, NotebookTarget.note(note)),
          title: Text(note.quote, maxLines: 4, overflow: TextOverflow.ellipsis),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (note.note.isNotEmpty)
                Text(note.note, maxLines: 4, overflow: TextOverflow.ellipsis),
              if (note.status != null)
                const Text(
                  'The original passage changed. This highlight is no longer attached.',
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _hit(TextHit hit) => ListTile(
    title: Text(hit.title, maxLines: 2, overflow: TextOverflow.ellipsis),
    subtitle: Text(hit.excerpt, maxLines: 5, overflow: TextOverflow.ellipsis),
    onTap: () => Navigator.pop(
      context,
      NotebookTarget.search(widget.bookId, hit, _term),
    ),
  );

  Widget _resultsList() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error case final message?) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Space.page),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(message),
              TextButton(
                onPressed: () => _search ? _find() : _loadNotes(_offset),
                child: Text(context.l10n.retry),
              ),
            ],
          ),
        ),
      );
    }
    final count = _search ? (_results?.hits.length ?? 0) : _notes.length;
    if (count == 0) {
      final message = !_search
          ? 'Select a passage in the original text and choose Add note to highlight it.'
          : _results == null
          ? 'Search the original text of downloaded chapters.'
          : _results!.next != null
          ? 'No matches in this section. Continue to search the remaining chapters.'
          : context.l10n.noMatchesFound;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Space.page),
          child: Text(message, textAlign: TextAlign.center),
        ),
      );
    }
    return ListView.separated(
      key: ValueKey((_search, _index, _offset, _current, _term)),
      itemCount: count,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, i) =>
          _search ? _hit(_results!.hits[i]) : _note(_notes[i]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final back = _search ? _history.isNotEmpty : _offset > 0;
    final next = _search ? _results?.next != null : _moreNotes;
    return Scaffold(
      appBar: AppBar(
        title: Text(_search ? context.l10n.search : 'Notes'),
        actions: [
          IconButton(
            tooltip: _search ? 'Notes' : context.l10n.search,
            onPressed: _changeMode,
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
            child: Column(
              children: [
                if (widget.index != null)
                  Padding(
                    padding: Space.gutter,
                    child: FilterChip(
                      label: Text(
                        _index == null ? 'Whole book' : 'This chapter',
                      ),
                      selected: _index != null,
                      onSelected: _changeScope,
                    ),
                  ),
                if (_search)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.page,
                      vertical: Space.sm,
                    ),
                    child: TextField(
                      controller: _query,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        hintText: context.l10n.search,
                        suffixIcon: IconButton(
                          tooltip: context.l10n.search,
                          onPressed: _loading ? null : _find,
                          icon: const Icon(Icons.search_rounded),
                        ),
                      ),
                      onChanged: (_) => setState(_reset),
                      onSubmitted: (_) => _find(),
                    ),
                  ),
                Expanded(child: _resultsList()),
                if (!_loading && _error == null && (back || next))
                  Wrap(
                    spacing: Space.md,
                    children: [
                      if (back)
                        TextButton(
                          onPressed: () => _search
                              ? _find(cursor: _history.last, back: true)
                              : _loadNotes(_offset - _limit),
                          child: const Text('Previous'),
                        ),
                      if (next)
                        TextButton(
                          onPressed: () => _search
                              ? _find(cursor: _results!.next)
                              : _loadNotes(_offset + _limit),
                          child: Text(context.l10n.next),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
