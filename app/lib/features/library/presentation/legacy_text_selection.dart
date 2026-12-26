part of 'backup_page.dart';

Future<List<int>?> _selectRecoveryBooks(
  BuildContext context,
  LegacyRecovery plan,
  List<LegacyRecoveryBook> choices,
  ValueChanged<ModalRoute<dynamic>> onRoute, {
  required bool illustrated,
}) {
  return showDialog<List<int>>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Dialog.fullscreen(
      child: _RecoveryBookSelection(
        plan: plan,
        choices: choices,
        onRoute: onRoute,
        illustrated: illustrated,
      ),
    ),
  );
}

class _RecoveryBookSelection extends StatefulWidget {
  const _RecoveryBookSelection({
    required this.plan,
    required this.choices,
    required this.onRoute,
    required this.illustrated,
  });

  final LegacyRecovery plan;
  final List<LegacyRecoveryBook> choices;
  final ValueChanged<ModalRoute<dynamic>> onRoute;
  final bool illustrated;

  @override
  State<_RecoveryBookSelection> createState() => _RecoveryBookSelectionState();
}

class _RecoveryBookSelectionState extends State<_RecoveryBookSelection> {
  final _search = TextEditingController();
  final _quantity = TextEditingController();
  final _scroll = ScrollController();
  final _selected = <int>{};
  // Preview numbers follow the frozen list, never the temporary slot IDs.
  late final _books = widget.choices;
  late final _all = List<int>.generate(
    _books.length,
    (i) => i,
    growable: false,
  );
  late List<int> _matches = _all;
  List<int>? _review;
  List<int>? _adjusting;
  Timer? _debounce;
  bool _exact = false, _selectedOnly = false;
  bool _invalidCount = false;
  late int _matchedChapters = widget.plan.chapters;
  int _chapters = 0;
  int _hidden = 0;
  bool _finished = false;

  bool get _current =>
      mounted && !_finished && ModalRoute.isCurrentOf(context) == true;
  bool get _filtered =>
      _search.text.trim().isNotEmpty || _quantity.text.trim().isNotEmpty;
  bool get _allMatched => _selected.length - _hidden == _matches.length;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _quantity.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _searchChanged(String _) {
    if (!_current || _review != null || _adjusting != null || _selectedOnly) {
      return;
    }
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
    if (!_current || _review != null || _adjusting != null) return;
    _debounce?.cancel();
    final query = _search.text.trim().toLowerCase();
    final amount = _quantity.text.trim();
    final count = positiveInteger(amount);
    final invalid = !_selectedOnly && amount.isNotEmpty && count == null;
    final all = !_selectedOnly && !_filtered;
    final matches = all ? _all : <int>[];
    var chapters = all ? widget.plan.chapters : 0;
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
                : !title.contains(query) &&
                      !book.author.toLowerCase().contains(query)) {
              continue;
            }
          }
        }
        matches.add(index);
        chapters += book.chapters;
        if (selected) hidden--;
      }
    }
    setState(() {
      _debounce = null;
      if (query.isEmpty) _exact = false;
      _invalidCount = invalid;
      _matches = matches;
      _matchedChapters = chapters;
      _hidden = hidden;
    });
  }

  void _showSelected(bool selectedOnly) {
    if (!_current ||
        _review != null ||
        _adjusting != null ||
        _debounce != null) {
      return;
    }
    FocusScope.of(context).unfocus();
    _selectedOnly = selectedOnly;
    _filter();
  }

  void _toggle(int index, List<int> displayed) {
    if (!_current ||
        _review != null ||
        _debounce != null ||
        !identical(displayed, _adjusting ?? _matches)) {
      return;
    }
    final book = _books[index];
    setState(() {
      if (_selected.remove(book.slot)) {
        _chapters -= book.chapters;
        if (_selectedOnly && _adjusting == null) {
          _matches.remove(index);
          _matchedChapters -= book.chapters;
        }
      } else {
        _selected.add(book.slot);
        _chapters += book.chapters;
      }
    });
  }

  void _toggleMatches(List<int> displayed, bool clear) {
    if (!_current ||
        _review != null ||
        _adjusting != null ||
        _debounce != null ||
        _selectedOnly ||
        displayed.isEmpty ||
        _invalidCount ||
        !identical(displayed, _matches) ||
        clear != _allMatched) {
      return;
    }
    setState(() {
      for (final index in displayed) {
        final book = _books[index];
        if (clear) {
          if (_selected.remove(book.slot)) _chapters -= book.chapters;
        } else if (_selected.add(book.slot)) {
          _chapters += book.chapters;
        }
      }
    });
  }

  void _preview() {
    if (!_current ||
        _selected.isEmpty ||
        _chapters <= 0 ||
        _review != null ||
        _debounce != null ||
        _invalidCount) {
      return;
    }
    FocusScope.of(context).unfocus();
    // Keep archive order and include selections outside the current search.
    setState(() {
      _review = List<int>.unmodifiable(
        _all.where((index) => _selected.contains(_books[index].slot)),
      );
    });
  }

  void _edit(List<int> reviewed) {
    if (!_current || !identical(reviewed, _review)) return;
    // Keep the reviewed rows and scroll position, including books hidden by
    // the search. Unchecking a row must leave it available to reselect.
    setState(() {
      _adjusting = reviewed;
      _review = null;
    });
  }

  void _backToResults() {
    if (!_current || _review != null || _adjusting == null) return;
    _adjusting = null;
    _selectedOnly = false;
    _filter();
  }

  void _confirm(List<int> reviewed) {
    if (!_current ||
        !identical(reviewed, _review) ||
        reviewed.isEmpty ||
        reviewed.length != _selected.length ||
        _chapters <= 0 ||
        reviewed.any((index) => !_selected.contains(_books[index].slot))) {
      return;
    }
    _finished = true;
    Navigator.pop<List<int>>(context, [
      for (final index in reviewed) _books[index].slot,
    ]);
  }

  void _cancel() {
    if (!_current) return;
    _finished = true;
    Navigator.pop(context);
  }

  Widget _heading(AppStrings s) {
    final review = _review;
    final displayed = _matches;
    final clear = _allMatched;
    final title = widget.illustrated
        ? s.backupIllustrated
        : s.backupRecoverText;
    final question = widget.illustrated
        ? s.backupIllustratedQuestion
        : s.backupRecoverTitle;
    final detail = widget.illustrated
        ? s.backupIllustratedDetail
        : s.backupRecoverDetail;
    return Padding(
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              review != null
                  ? question
                  : _adjusting != null
                  ? s.libraryCareEditReviewed
                  : title,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: Space.md),
          if (review != null) ...[
            Text(detail(_chapters, review.length)),
            if (review.length < widget.plan.books) ...[
              const SizedBox(height: Space.sm),
              Text(s.libraryCareArchiveExcluded),
            ],
          ] else if (_adjusting != null)
            Text(s.libraryCareArchiveAdjustHint)
          else if (_selectedOnly) ...[
            Text(
              s.libraryCareSelectedBooks,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => _showSelected(false),
                label: Text(s.libraryCareReturnToMatches),
              ),
            ),
          ] else ...[
            Text(detail(widget.plan.chapters, widget.plan.books)),
            const SizedBox(height: Space.md),
            if (_books.length > 1) ...[
              TextField(
                controller: _search,
                onChanged: _searchChanged,
                onSubmitted: (_) => _filter(),
                textInputAction: TextInputAction.search,
                enableIMEPersonalizedLearning: false,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: _exact
                      ? s.libraryCareExactTitle
                      : s.communitySearchStories,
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
                enableIMEPersonalizedLearning: false,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: _searchChanged,
                onSubmitted: (_) => _filter(),
                decoration: InputDecoration(
                  labelText: widget.illustrated
                      ? s.backupIllustratedExact
                      : s.libraryCareExactMissing,
                  prefixIcon: const Icon(Icons.numbers_rounded),
                  errorText: _invalidCount && _debounce == null
                      ? s.libraryCareCountError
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
            ],
            if (_debounce != null)
              const LoadingBar()
            else if (_matches.isEmpty && !_invalidCount)
              Padding(
                padding: const EdgeInsets.only(top: Space.md),
                child: Semantics(
                  liveRegion: true,
                  child: Text(s.migrationNone),
                ),
              )
            else if (_matches.isNotEmpty && _books.length > 1) ...[
              if (_filtered)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    widget.illustrated
                        ? s.backupIllustratedCounts(
                            _matchedChapters,
                            _matches.length,
                          )
                        : s.libraryCareMatchedTotals(
                            s.formatNumber(_matches.length),
                            s.formatNumber(_matchedChapters),
                          ),
                  ),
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

  Widget _row(AppStrings s, int index, List<int> displayed) {
    final book = _books[index];
    final details = Text(
      [
        if (book.author.isNotEmpty) book.author,
        widget.illustrated
            ? s.backupIllustratedChapters(book.chapters)
            : s.libraryCareArchiveChapters(book.chapters),
        if (_books.length > 1) s.libraryCarePreviewNumber(index + 1),
      ].join('\n'),
    );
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
      onChanged: _debounce != null ? null : (_) => _toggle(index, displayed),
    );
  }

  Widget _actions(AppStrings s, List<int>? review) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: Space.md,
      vertical: Space.sm,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  [
                    s.libraryCareArchiveSelection(_selected.length, _chapters),
                    if (_hidden > 0 &&
                        review == null &&
                        _adjusting == null &&
                        _debounce == null)
                      s.recoveryHiddenSelected(_hidden),
                  ].join('\n'),
                ),
              ),
            ),
            if (_books.length > 4)
              IconButton(
                tooltip: s.activityBackToTop,
                icon: const Icon(Icons.vertical_align_top_rounded),
                onPressed: () {
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                },
              ),
          ],
        ),
        const SizedBox(height: Space.xs),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (review == null && _adjusting != null)
              TextButton(
                onPressed: _backToResults,
                child: Text(s.libraryCareReturnToMatches),
              )
            else if (review == null &&
                _books.length > 1 &&
                (_selected.isNotEmpty || _selectedOnly))
              FilterChip(
                label: Text(s.libraryCareSelectedBooks),
                selected: _selectedOnly,
                onSelected: _debounce == null ? _showSelected : null,
              ),
            TextButton(onPressed: _cancel, child: Text(s.cancel)),
            if (review != null)
              TextButton(
                onPressed: () => _edit(review),
                child: Text(s.libraryCareEditReviewed),
              ),
            if (review == null)
              FilledButton(
                onPressed:
                    _selected.isEmpty || _debounce != null || _invalidCount
                    ? null
                    : _preview,
                child: Text(s.recoveryReviewSelection),
              )
            else
              FilledButton(
                onPressed: () => _confirm(review),
                child: Text(
                  widget.illustrated
                      ? s.backupIllustratedConfirm
                      : s.backupRecoverConfirm,
                ),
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
    final review = _review;
    final rows = review ?? _adjusting ?? _matches;
    return PopScope<List<int>>(
      canPop: review == null && _adjusting == null,
      onPopInvokedWithResult: (popped, _) {
        if (popped || !_current || !identical(review, _review)) return;
        if (review != null) {
          setState(() => _review = null);
        } else {
          _backToResults();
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
                        controller: _scroll,
                        key: review != null || _adjusting != null
                            ? ObjectKey(rows)
                            : _selectedOnly
                            ? const PageStorageKey('legacy-text-selected')
                            : const PageStorageKey('legacy-text-selection'),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverToBoxAdapter(child: _heading(s)),
                          SliverList.builder(
                            itemCount: rows.length,
                            itemBuilder: (_, index) =>
                                _row(s, rows[index], rows),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: box.maxHeight * .42,
                      ),
                      child: SingleChildScrollView(
                        key: ValueKey((review != null, _adjusting != null)),
                        primary: false,
                        child: _actions(s, review),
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
