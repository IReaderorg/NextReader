part of 'settings_page.dart';

class _RuleBookPicker extends StatefulWidget {
  const _RuleBookPicker({required this.tools, required this.kind});
  final RuleTools tools;
  final RuleKind kind;

  @override
  State<_RuleBookPicker> createState() => _RuleBookPickerState();
}

class _RuleBookPickerState extends State<_RuleBookPicker> {
  static const _size = 50;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  String _applied = '';
  int _offset = 0;
  late Future<List<RuleBook>> _books = _load();

  Future<List<RuleBook>> _load() =>
      widget.tools.booksForRules(widget.kind, query: _applied, offset: _offset);

  void _page(int offset) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _offset = offset;
      _books = _load();
    });
  }

  void _search() {
    _applied = _query.text.trim();
    _page(0);
    FocusScope.of(context).unfocus();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return FutureBuilder(
      future: _books,
      builder: (context, result) {
        final rows = result.connectionState == ConnectionState.done
            ? result.data
            : null;
        final count = rows == null ? 0 : rows.length.clamp(0, _size);
        return ListView.builder(
          controller: _scroll,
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
                  TextField(
                    controller: _query,
                    textInputAction: TextInputAction.search,
                    maxLength: 128,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      counterText: '',
                      labelText: s.search,
                      suffixIcon: IconButton(
                        tooltip: s.search,
                        icon: const Icon(Icons.search_rounded),
                        onPressed: _search,
                      ),
                    ),
                  ),
                  const SizedBox(height: Space.md),
                  if (result.hasError)
                    TextButton(
                      onPressed: () => _page(_offset),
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
                  if (_offset > 0)
                    TextButton(
                      onPressed: () => _page(_offset - _size),
                      child: Text(s.back),
                    ),
                  if (rows != null && rows.length > _size)
                    TextButton(
                      onPressed: () => _page(_offset + _size),
                      child: Text(s.next),
                    ),
                ],
              );
            }
            final book = rows![index - 1];
            return ListTile(
              key: ValueKey(book.id),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: Space.md,
                vertical: Space.sm,
              ),
              leading: Icon(
                Icons.menu_book,
                color: Theme.of(context).colorScheme.primary,
              ),
              title: MetadataLabel(book.title, maxLines: 2),
              subtitle: Text(s.cleanupCount(book.count.toString())),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.pop(context, book),
            );
          },
        );
      },
    );
  }
}
