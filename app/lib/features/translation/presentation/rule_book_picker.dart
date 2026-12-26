part of 'settings_page.dart';

class _RuleBookPicker extends StatefulWidget {
  const _RuleBookPicker({
    required this.tools,
    required this.kind,
    required this.selectedId,
  });
  final RuleTools tools;
  final RuleKind kind;
  final int? selectedId;

  @override
  State<_RuleBookPicker> createState() => _RuleBookPickerState();
}

class _RuleBookPickerState extends State<_RuleBookPicker> {
  static const _size = 50;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  String _applied = '';
  int _offset = 0;
  int _request = 0;
  List<RuleBook>? _books;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_RuleBookPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.tools, oldWidget.tools) && widget.kind == oldWidget.kind) {
      return;
    }
    _debounce?.cancel();
    _debounce = null;
    _query.clear();
    _applied = '';
    _page(0);
  }

  // Keep one bounded Rust lookup in flight. If typing or paging overtakes
  // it, discard its result and load only the newest settled request.
  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    while (mounted) {
      final request = _request;
      final query = _applied;
      final offset = _offset;
      List<RuleBook>? result;
      try {
        result = await widget.tools.booksForRules(
          widget.kind,
          query: query,
          offset: offset,
        );
      } catch (_) {
        // The retry below is tied to this exact query and page.
        result = null;
      }
      if (!mounted) return;
      if (request != _request) {
        if (_debounce == null) continue;
        // A newer edit is still settling. Let its timer own the next read.
        _loading = false;
        return;
      }
      setState(() {
        _books = result;
        _failed = result == null;
        _loading = false;
      });
      return;
    }
  }

  void _page(int offset) {
    _request++;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _offset = offset;
      _books = null;
      _failed = false;
    });
    _load();
  }

  void _search({bool submit = false}) {
    _debounce?.cancel();
    _debounce = null;
    if (submit) FocusScope.of(context).unfocus();
    final query = _query.text.trim();
    if (_applied == query && (!submit || _offset == 0) &&
        (_books != null || _loading)) {
      setState(() {});
      return;
    }
    _applied = query;
    _page(0);
  }

  void _typed(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty || value.trim() == _applied) {
      _search();
      return;
    }
    final changed = _debounce == null;
    _debounce = Timer(const Duration(milliseconds: 280), _search);
    if (changed) setState(() {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final request = _request;
    final selectedId = widget.selectedId;
    bool current() =>
        mounted &&
        request == _request &&
        widget.selectedId == selectedId &&
        _debounce == null &&
        _query.text.trim() == _applied &&
        ModalRoute.isCurrentOf(context) == true;
    void navigate(int offset) {
      if (current() && !_loading) _page(offset);
    }
    final rows = _debounce == null ? _books : null;
    final count = rows == null ? 0 : rows.length.clamp(0, _size);
    return Scrollbar(
      controller: _scroll,
      child: ListView.builder(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: Space.sheet,
          itemCount: count + 2,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.cleanupBooks,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: Space.md),
                  _RuleSearchField(
                    controller: _query,
                    books: true,
                    onChanged: _typed,
                    onSubmitted: (_) => _search(submit: true),
                  ),
                  const SizedBox(height: Space.md),
                  if (_failed && _debounce == null)
                    TextButton(
                      onPressed: () => navigate(_offset),
                      child: Text(s.retry),
                    )
                  else if (rows == null)
                    const LinearProgressIndicator()
                  else if (rows.isEmpty)
                    Text(s.noMatchesFound),
                ],
              );
            }
            if (index > count) {
              return Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  if (_offset > 0 && _debounce == null)
                    TextButton(
                      onPressed: () => navigate(_offset - _size),
                      child: Text(s.back),
                    ),
                  if (rows != null && rows.length > _size)
                    TextButton(
                      onPressed: () => navigate(_offset + _size),
                      child: Text(s.next),
                    ),
                ],
              );
            }
            final book = rows![index - 1];
            return ListTile(
              key: ValueKey(book.id),
              selected: widget.selectedId == book.id,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: Space.md,
                vertical: Space.sm,
              ),
              leading: Icon(
                Icons.menu_book,
                color: Theme.of(context).colorScheme.primary,
              ),
              title: MetadataLabel(book.title, maxLines: 2),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (book.author.isNotEmpty)
                    MetadataLabel(book.author, maxLines: 1),
                  Text(s.cleanupCount(s.formatNumber(book.count))),
                ],
              ),
              trailing: widget.selectedId == book.id
                  ? const Icon(Icons.check_rounded)
                  : const Icon(Icons.chevron_right),
              onTap: () {
                if (current() && identical(_books, rows)) {
                  Navigator.pop(context, book);
                }
              },
            );
          },
        ),
    );
  }
}
