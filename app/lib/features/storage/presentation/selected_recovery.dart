part of 'personal_panel.dart';

Future<List<int>?> _selectRecovery(
  BuildContext context,
  PersonalRecoveryOptions options,
  String destination,
  String selection,
  ValueChanged<ModalRoute<dynamic>> onRoute,
  bool Function() valid,
) async {
  if (!valid() || personalSyncHidden(context) ||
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
          key: ObjectKey(options.choices),
          options: options,
          destination: destination,
          selection: selection,
          valid: valid,
        ),
      );
    },
  );
}

class _RecoverySelection extends StatefulWidget {
  const _RecoverySelection({
    super.key,
    required this.options,
    required this.destination,
    required this.selection,
    required this.valid,
  });

  final PersonalRecoveryOptions options;
  final String destination;
  final String selection;
  final bool Function() valid;

  @override
  State<_RecoverySelection> createState() => _RecoverySelectionState();
}

class _RecoverySelectionState extends State<_RecoverySelection> {
  final _search = TextEditingController();
  final _quantity = TextEditingController();
  final _selected = <int>{};
  // Keep the original preview ordinals throughout search and review. Only
  // the approved slots from that immutable preview go back to the store.
  late final _books = widget.options.choices;
  late final _all = List<int>.generate(_books.length, (i) => i, growable: false);
  late List<int> _matches = _all;
  List<int>? _review;
  Timer? _debounce;
  bool _exact = false, _selectedOnly = false, _invalid = false;
  bool _finished = false;
  int _pending = 0;
  int _hidden = 0;

  bool get _filtered =>
      _search.text.trim().isNotEmpty || _quantity.text.trim().isNotEmpty;
  bool get _allMatched => _selected.length - _hidden == _matches.length;
  bool get _active =>
      mounted &&
      !_finished &&
      widget.valid() &&
      ModalRoute.isCurrentOf(context) == true &&
      !personalSyncHidden(context);

  @override
  void dispose() {
    _debounce?.cancel();
    _quantity.dispose();
    _search.dispose();
    super.dispose();
  }

  void _changed(String _) {
    if (!_active || _review != null || _selectedOnly) return;
    _debounce?.cancel();
    if (!_filtered) {
      _filter();
      return;
    }
    setState(() {
      _debounce = Timer(const Duration(milliseconds: 200), _filter);
    });
  }

  void _filter() {
    if (!_active || _review != null) return;
    _debounce?.cancel();
    final query = _search.text.trim().toLowerCase();
    final amount = _quantity.text.trim();
    final count = positiveInteger(amount, allowZero: true);
    final invalid = !_selectedOnly && amount.isNotEmpty && count == null;
    final all = !_selectedOnly && !_filtered;
    final matches = all ? _all : <int>[];
    var hidden = all ? 0 : _selected.length;
    if (!all && !invalid) {
      for (final index in _all) {
        final book = _books[index];
        final selected = _selected.contains(book.slot);
        if (_selectedOnly) {
          if (!selected) continue;
        } else {
          if (count != null && book.chapters != count) continue;
          if (query.isNotEmpty) {
            final title = book.title.trim().toLowerCase();
            if (_exact
                ? title != query
                : !title.contains(query) && !book.author.toLowerCase().contains(query)) {
              continue;
            }
          }
        }
        matches.add(index);
        if (selected) hidden--;
      }
    }
    setState(() {
      _debounce = null;
      if (query.isEmpty) _exact = false;
      _invalid = invalid;
      _matches = matches;
      _hidden = hidden;
    });
  }

  void _showSelected(bool selectedOnly) {
    if (!_active || _review != null || _debounce != null) return;
    FocusScope.of(context).unfocus();
    _selectedOnly = selectedOnly;
    _filter();
  }

  void _select(int index, bool selected) {
    final book = _books[index];
    final changed = selected ? _selected.add(book.slot) : _selected.remove(book.slot);
    if (changed && book.chapters == 0) _pending += selected ? 1 : -1;
  }

  void _toggle(List<int> displayed, int index, bool selected) {
    if (!_active || _review != null || _debounce != null ||
        !identical(displayed, _matches)) return;
    setState(() {
      _select(index, selected);
      if (_selectedOnly && !selected) {
        _matches = List.of(displayed)..remove(index);
      }
    });
  }

  void _toggleMatches(List<int> displayed, bool clear) {
    if (!_active || _review != null || _debounce != null ||
        _selectedOnly || _invalid || displayed.isEmpty ||
        !identical(displayed, _matches) || clear != _allMatched) return;
    setState(() {
      for (final index in displayed) {
        _select(index, !clear);
      }
    });
  }

  void _preview() {
    if (!_active || _selected.isEmpty || _review != null ||
        _debounce != null || _invalid) return;
    FocusScope.of(context).unfocus();
    // Rebuild from the complete preview, never from the filtered rows.
    // The confirmation and its result share this immutable snapshot.
    setState(() {
      _review = List<int>.unmodifiable(
        _all.where((index) => _selected.contains(_books[index].slot)),
      );
    });
  }

  void _confirm(List<int> reviewed) {
    if (!_active || !identical(reviewed, _review) || reviewed.isEmpty ||
        reviewed.length != _selected.length || _debounce != null) return;
    final slots = [for (final index in reviewed) _books[index].slot];
    if (!slots.every(_selected.contains)) return;
    _finished = true;
    Navigator.pop<List<int>>(context, slots);
  }

  void _cancel() {
    if (!mounted || _finished || ModalRoute.isCurrentOf(context) != true) return;
    _finished = true;
    _debounce?.cancel();
    Navigator.pop(context);
  }

  void _edit() {
    if (_active) setState(() => _review = null);
  }

  Widget _heading(AppStrings s, TextTheme type) {
    final preview = widget.options.preview;
    final reviewing = _review != null;
    final displayed = _matches;
    final clear = _allMatched;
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
          Text(widget.destination, style: type.titleMedium),
          const SizedBox(height: Space.sm),
          Text(s.personalRecoveryScope),
          const SizedBox(height: Space.sm),
          Text(widget.selection),
          if (!reviewing && !_selectedOnly) ...[
            const Divider(),
            Text(s.personalRecoveryCounts(
              preview.added,
              preview.pending,
              preview.duplicates,
              preview.unavailable,
            )),
          ],
          if ((reviewing || _selectedOnly) ? _pending > 0 : preview.pending > 0)
            Text(s.personalRecoveryPendingHint),
          if (!reviewing && _selectedOnly) ...[
            const Divider(),
            Semantics(
              header: true,
              child: Text(s.libraryCareSelectedBooks, style: type.titleMedium),
            ),
          ] else if (!reviewing && _books.length > 1) ...[
            const SizedBox(height: Space.md),
            TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              onChanged: _changed,
              onSubmitted: (_) => _filter(),
              decoration: InputDecoration(
                labelText: _exact ? s.libraryCareExactTitle : s.communitySearchStories,
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: s.clearSearch,
                        onPressed: () {
                          _search.clear();
                          _filter();
                        },
                        icon: const Icon(Icons.clear),
                      ),
              ),
            ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _quantity,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.search,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              onChanged: _changed,
              onSubmitted: (_) => _filter(),
              decoration: InputDecoration(
                labelText: s.libraryCareExactChapters,
                prefixIcon: const Icon(Icons.numbers_rounded),
                errorText: _invalid && _debounce == null
                    ? s.libraryCareRecoveryCountError
                    : null,
                errorMaxLines: 3,
              ),
            ),
            if (_filtered)
              Wrap(
                spacing: Space.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_search.text.trim().isNotEmpty)
                    FilterChip(
                      label: Text(s.libraryCareExactTitle),
                      selected: _exact,
                      onSelected: (value) {
                        _exact = value;
                        _filter();
                      },
                    ),
                  TextButton(
                    onPressed: () {
                      _search.clear();
                      _quantity.clear();
                      _filter();
                    },
                    child: Text(s.clearFilters),
                  ),
                ],
              ),
            if (_debounce != null)
              const LoadingBar()
            else if (!_invalid && displayed.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.md),
                child: Semantics(liveRegion: true, child: Text(s.migrationNone)),
              )
            else if (displayed.isNotEmpty) ...[
              Semantics(
                liveRegion: true,
                child: Text(s.libraryCareRuleMatches(
                  s.formatNumber(displayed.length),
                  s.formatNumber(_books.length),
                )),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () => _toggleMatches(displayed, clear),
                  child: Text(
                    clear
                        ? s.libraryCareDeselectMatches(displayed.length)
                        : s.libraryCareSelectMatches(displayed.length),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _row(AppStrings s, List<int> displayed, int index) {
    final book = _books[index];
    final detail = Text([
      if (book.author.isNotEmpty) book.author,
      s.recoveryBookChapters(book.chapters, book.downloaded),
      if (book.chapters == 0) s.recoveryPendingMigration,
      if (_books.length > 1) s.libraryCarePreviewNumber(index + 1),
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
      onChanged: _debounce != null
          ? null
          : (value) => _toggle(displayed, index, value == true),
    );
  }

  Widget _actions(AppStrings s, List<int>? review) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text([
            s.downloadSelectionCount(s.formatNumber(_selected.length)),
            s.recoverySelectedCounts(_selected.length - _pending, _pending),
            if (review == null && _debounce == null && _hidden > 0)
              s.recoveryHiddenSelected(_hidden),
          ].join('\n')),
        ),
        const SizedBox(height: Space.xs),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          children: [
            TextButton(onPressed: _cancel, child: Text(s.cancel)),
            if (review != null)
              TextButton(onPressed: _edit, child: Text(s.edit)),
            if (review == null && _books.length > 1 &&
                (_selectedOnly || _selected.isNotEmpty))
              TextButton(
                onPressed: _debounce != null
                    ? null
                    : () => _showSelected(!_selectedOnly),
                child: Text(_selectedOnly
                    ? s.libraryCareReturnToMatches
                    : s.libraryCareSelectedBooks),
              ),
            FilledButton(
              onPressed: _selected.isEmpty || _debounce != null || _invalid
                  ? null
                  : review == null
                  ? _preview
                  : () => _confirm(review),
              child: Text(
                review == null ? s.recoveryReviewSelection : s.personalRecoveryApply,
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
    if (personalSyncHidden(context) || !widget.valid()) {
      return SafeArea(
        child: Center(
          child: TextButton(
            onPressed: _cancel,
            child: Text(s.cancel),
          ),
        ),
      );
    }
    final rows = _review ?? _matches;
    return PopScope<List<int>>(
      canPop: _review == null && !_selectedOnly,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_review != null) {
          _edit();
        } else if (_selectedOnly) {
          _showSelected(false);
        }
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
                        key: _review != null
                            ? ObjectKey(_review)
                            : PageStorageKey(('recovery-selection', _selectedOnly)),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverToBoxAdapter(
                            child: _heading(s, Theme.of(context).textTheme),
                          ),
                          SliverList.builder(
                            itemCount: rows.length,
                            itemBuilder: (_, index) => _row(s, rows, rows[index]),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: box.maxHeight * .42),
                      child: SingleChildScrollView(
                        primary: false,
                        child: _actions(s, _review),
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
