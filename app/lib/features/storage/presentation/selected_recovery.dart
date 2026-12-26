part of 'personal_panel.dart';

Future<List<int>?> _selectRecovery(
  BuildContext context,
  PersonalRecoveryOptions options,
  String destination,
  String selection,
  ValueChanged<ModalRoute<dynamic>> onRoute,
) async {
  if (personalSyncHidden(context) ||
      ModalRoute.isCurrentOf(context) != true ||
      options.choices.isEmpty) {
    return null;
  }
  return showDialog<List<int>>(
    context: context,
    barrierDismissible: false,
    builder: (context) {
      onRoute(ModalRoute.of(context)!);
      return Dialog.fullscreen(
        child: _RecoverySelection(
          options: options,
          destination: destination,
          selection: selection,
        ),
      );
    },
  );
}

class _RecoverySelection extends StatefulWidget {
  const _RecoverySelection({
    required this.options,
    required this.destination,
    required this.selection,
  });

  final PersonalRecoveryOptions options;
  final String destination;
  final String selection;

  @override
  State<_RecoverySelection> createState() => _RecoverySelectionState();
}

class _RecoverySelectionState extends State<_RecoverySelection> {
  final _search = TextEditingController();
  final _selected = <int>{};
  late final _books = List<PersonalRecoveryBook>.unmodifiable(
    widget.options.choices,
  );
  late List<PersonalRecoveryBook> _matches = _books;
  List<PersonalRecoveryBook>? _review;
  int _pending = 0;
  int _hidden = 0;

  bool get _active =>
      mounted &&
      ModalRoute.isCurrentOf(context) == true &&
      !personalSyncHidden(context);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _filter(String value) {
    if (!_active || _review != null) return;
    final query = value.trim().toLowerCase();
    setState(() {
      _matches = query.isEmpty
          ? _books
          : [
              for (final book in _books)
                if (book.title.toLowerCase().contains(query) ||
                    book.author.toLowerCase().contains(query))
                  book,
            ];
      _hidden = _selected.length -
          _matches.where((book) => _selected.contains(book.slot)).length;
    });
  }

  void _toggle(PersonalRecoveryBook book) {
    if (!_active || _review != null) return;
    setState(() {
      final added = _selected.add(book.slot);
      if (!added) _selected.remove(book.slot);
      if (book.chapters == 0) _pending += added ? 1 : -1;
    });
  }

  void _toggleAll() {
    if (!_active || _review != null || _search.text.trim().isNotEmpty) return;
    setState(() {
      final clear = _selected.length == _books.length;
      _selected.clear();
      _pending = 0;
      if (!clear) {
        for (final book in _books) {
          _selected.add(book.slot);
          if (book.chapters == 0) _pending++;
        }
      }
    });
  }

  void _preview() {
    if (!_active || _selected.isEmpty || _review != null) return;
    FocusScope.of(context).unfocus();
    // Rebuild from the complete preview, never from the filtered rows.
    // The confirmation and its result share this immutable snapshot.
    setState(() {
      _review = List.unmodifiable(
        _books.where((book) => _selected.contains(book.slot)),
      );
    });
  }

  void _confirm() {
    final reviewed = _review;
    if (!_active || reviewed == null || reviewed.isEmpty) return;
    Navigator.pop(context, [for (final book in reviewed) book.slot]);
  }

  void _edit() {
    if (_active) setState(() => _review = null);
  }

  Widget _heading(AppStrings s, TextTheme type) {
    final preview = widget.options.preview;
    final reviewing = _review != null;
    return Padding(
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              reviewing ? s.recoveryReviewSelection : s.personalRecoveryTitle,
              style: type.titleLarge,
            ),
          ),
          const SizedBox(height: Space.sm),
          Text(
            widget.destination,
            textDirection: widget.destination.startsWith('https://')
                ? TextDirection.ltr
                : null,
            style: type.titleMedium,
          ),
          const SizedBox(height: Space.sm),
          Text(s.personalRecoveryScope),
          const SizedBox(height: Space.sm),
          Text(widget.selection),
          if (!reviewing) ...[
            const Divider(),
            Text(s.personalRecoveryCounts(
              preview.added,
              preview.pending,
              preview.duplicates,
              preview.unavailable,
            )),
          ],
          if (reviewing ? _pending > 0 : preview.pending > 0)
            Text(s.personalRecoveryPendingHint),
          if (!reviewing) ...[
            const SizedBox(height: Space.md),
            TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              onChanged: _filter,
              decoration: InputDecoration(
                labelText: s.communitySearchStories,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: s.clearSearch,
                        onPressed: () {
                          _search.clear();
                          _filter('');
                        },
                        icon: const Icon(Icons.clear),
                      ),
              ),
            ),
            if (_search.text.trim().isEmpty)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _toggleAll,
                  child: Text(
                    _selected.length == _books.length
                        ? s.deselectAll
                        : s.selectAll,
                  ),
                ),
              ),
            if (_matches.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.md),
                child: Text(s.migrationNone),
              ),
          ],
        ],
      ),
    );
  }

  Widget _row(AppStrings s, PersonalRecoveryBook book) {
    final detail = Text([
      if (book.author.isNotEmpty) book.author,
      s.recoveryBookChapters(book.chapters, book.downloaded),
      if (book.chapters == 0) s.recoveryPendingMigration,
    ].join('\n'));
    if (_review != null) {
      return ListTile(
        key: ValueKey(book.slot),
        title: Text(book.title),
        subtitle: detail,
      );
    }
    return CheckboxListTile(
      key: ValueKey(book.slot),
      controlAffinity: ListTileControlAffinity.leading,
      value: _selected.contains(book.slot),
      title: Text(book.title),
      subtitle: detail,
      onChanged: (_) => _toggle(book),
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
            s.recoverySelectedCounts(_selected.length - _pending, _pending),
            if (_review == null && _hidden > 0) s.recoveryHiddenSelected(_hidden),
          ].join('\n')),
        ),
        const SizedBox(height: Space.xs),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          children: [
            TextButton(
              onPressed: () {
                if (_active) Navigator.pop(context);
              },
              child: Text(s.cancel),
            ),
            if (_review != null)
              TextButton(onPressed: _edit, child: Text(s.edit)),
            FilledButton(
              onPressed: _selected.isEmpty
                  ? null
                  : _review == null
                  ? _preview
                  : _confirm,
              child: Text(
                _review == null ? s.recoveryReviewSelection : s.personalRecoveryApply,
              ),
            ),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (personalSyncHidden(context)) {
      return SafeArea(
        child: Center(
          child: TextButton(
            onPressed: () {
              if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context);
            },
            child: Text(s.cancel),
          ),
        ),
      );
    }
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
                            ? const PageStorageKey('recovery-selection')
                            : ObjectKey(_review),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverToBoxAdapter(
                            child: _heading(s, Theme.of(context).textTheme),
                          ),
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
