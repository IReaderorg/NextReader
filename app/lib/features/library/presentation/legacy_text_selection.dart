part of 'backup_page.dart';

Future<List<int>?> _selectLegacyText(
  BuildContext context,
  LegacyRecovery plan,
  List<LegacyRecoveryBook> choices,
  ValueChanged<ModalRoute<dynamic>> onRoute,
) {
  return showDialog<List<int>>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Dialog.fullscreen(
      child: _LegacyTextSelection(
        plan: plan,
        choices: choices,
        onRoute: onRoute,
      ),
    ),
  );
}

class _LegacyTextSelection extends StatefulWidget {
  const _LegacyTextSelection({
    required this.plan,
    required this.choices,
    required this.onRoute,
  });

  final LegacyRecovery plan;
  final List<LegacyRecoveryBook> choices;
  final ValueChanged<ModalRoute<dynamic>> onRoute;

  @override
  State<_LegacyTextSelection> createState() => _LegacyTextSelectionState();
}

class _LegacyTextSelectionState extends State<_LegacyTextSelection> {
  final _search = TextEditingController();
  final _selected = <int>{};
  late final _books = List<LegacyRecoveryBook>.unmodifiable(widget.choices);
  late List<LegacyRecoveryBook> _matches = _books;
  List<LegacyRecoveryBook>? _review;
  Timer? _debounce;
  String _query = '';
  int _chapters = 0;
  int _hidden = 0;
  bool _finished = false;

  bool get _current =>
      mounted && !_finished && ModalRoute.isCurrentOf(context) == true;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _searchChanged(String value) {
    if (!_current || _review != null) return;
    _debounce?.cancel();
    final query = value.trim().toLowerCase();
    if (query.isEmpty || query == _query) {
      _filter(query);
      return;
    }
    setState(() {
      _debounce = Timer(const Duration(milliseconds: 200), () {
        if (mounted && !_finished && _review == null) _filter(query);
      });
    });
  }

  void _filter(String query) {
    setState(() {
      _debounce = null;
      _query = query;
      _matches = query.isEmpty
          ? _books
          : [
              for (final book in _books)
                if (book.title.toLowerCase().contains(query) ||
                    book.author.toLowerCase().contains(query))
                  book,
            ];
      _hidden = query.isEmpty
          ? 0
          : _selected.length -
                _matches.where((book) => _selected.contains(book.slot)).length;
    });
  }

  void _toggle(LegacyRecoveryBook book) {
    if (!_current || _review != null || _debounce != null) return;
    setState(() {
      if (_selected.remove(book.slot)) {
        _chapters -= book.chapters;
      } else {
        _selected.add(book.slot);
        _chapters += book.chapters;
      }
    });
  }

  void _toggleAll() {
    if (!_current ||
        _review != null ||
        _debounce != null ||
        _search.text.trim().isNotEmpty ||
        _query.isNotEmpty) {
      return;
    }
    setState(() {
      final clear = _selected.length == _books.length;
      _selected.clear();
      _chapters = 0;
      if (!clear) {
        for (final book in _books) {
          _selected.add(book.slot);
          _chapters += book.chapters;
        }
      }
    });
  }

  void _preview() {
    if (!_current || _selected.isEmpty || _review != null || _debounce != null) {
      return;
    }
    FocusScope.of(context).unfocus();
    // Keep archive order and include selections outside the current search.
    setState(() {
      _review = List.unmodifiable(
        _books.where((book) => _selected.contains(book.slot)),
      );
    });
  }

  void _edit() {
    if (_current) setState(() => _review = null);
  }

  void _confirm() {
    final reviewed = _review;
    if (!_current || reviewed == null || reviewed.isEmpty) return;
    _finished = true;
    Navigator.pop<List<int>>(context, [for (final book in reviewed) book.slot]);
  }

  void _cancel() {
    if (!_current) return;
    _finished = true;
    Navigator.pop(context);
  }

  Widget _heading(AppStrings s) {
    final review = _review;
    return Padding(
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              review == null ? s.backupRecoverText : s.backupRecoverTitle,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: Space.md),
          if (review != null)
            Text(s.backupRecoverDetail(_chapters, review.length))
          else ...[
            Text(s.backupRecoverDetail(widget.plan.chapters, widget.plan.books)),
            const SizedBox(height: Space.md),
            TextField(
              controller: _search,
              onChanged: _searchChanged,
              textInputAction: TextInputAction.search,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: s.communitySearchStories,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: s.clearSearch,
                        onPressed: () {
                          _search.clear();
                          _searchChanged('');
                        },
                        icon: const Icon(Icons.clear),
                      ),
              ),
            ),
            if (_debounce != null)
              const LoadingBar()
            else if (_matches.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Space.md),
                child: Text(s.migrationNone),
              )
            else if (_query.isEmpty)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _toggleAll,
                  child: Text(
                    _selected.length == _books.length ? s.deselectAll : s.selectAll,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _row(AppStrings s, LegacyRecoveryBook book) {
    final details = Text([
      if (book.author.isNotEmpty) book.author,
      s.libraryCareArchiveChapters(book.chapters),
    ].join('\n'));
    if (_review != null) {
      return ListTile(
        key: ValueKey(book.slot),
        title: Text(book.title),
        subtitle: details,
      );
    }
    return CheckboxListTile(
      key: ValueKey(book.slot),
      title: Text(book.title),
      subtitle: details,
      controlAffinity: ListTileControlAffinity.leading,
      value: _selected.contains(book.slot),
      onChanged: _debounce != null ? null : (_) => _toggle(book),
    );
  }

  Widget _actions(AppStrings s) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text([
            s.libraryCareArchiveSelection(_selected.length, _chapters),
            if (_hidden > 0 && _review == null && _debounce == null)
              s.recoveryHiddenSelected(_hidden),
          ].join('\n')),
        ),
        const SizedBox(height: Space.xs),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          children: [
            TextButton(onPressed: _cancel, child: Text(s.cancel)),
            if (_review != null)
              TextButton(onPressed: _edit, child: Text(s.edit)),
            if (_review == null)
              FilledButton(
                onPressed: _selected.isEmpty || _debounce != null ? null : _preview,
                child: Text(s.recoveryReviewSelection),
              )
            else
              FilledButton(
                onPressed: _confirm,
                child: Text(s.backupRecoverConfirm),
              ),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    // ModalRoute.of subscribes this dialog to route visibility changes.
    widget.onRoute(ModalRoute.of(context)!);
    final s = context.l10n;
    final rows = _review ?? _matches;
    return PopScope<List<int>>(
      canPop: _review == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _review != null) _edit();
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  children: [
                    Expanded(
                      child: CustomScrollView(
                        key: _review == null
                            ? const PageStorageKey('legacy-text-selection')
                            : ObjectKey(_review),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverToBoxAdapter(child: _heading(s)),
                          SliverList.builder(
                            itemCount: rows.length,
                            itemBuilder: (_, index) => _row(s, rows[index]),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: box.maxHeight * .42),
                      child: SingleChildScrollView(
                        primary: false,
                        child: _actions(s),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
