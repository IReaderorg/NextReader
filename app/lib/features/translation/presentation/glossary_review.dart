part of 'settings_page.dart';

class _GlossaryReview extends StatefulWidget {
  const _GlossaryReview({
    required this.destination,
    required this.account,
    required this.terms,
    required this.current,
  });

  final String destination;
  final String account;
  final List<GlossaryUploadTerm> terms;
  final bool Function() current;

  @override
  State<_GlossaryReview> createState() => _GlossaryReviewState();
}

class _GlossaryReviewState extends State<_GlossaryReview> {
  final _query = TextEditingController();
  final _selected = <String>{};
  final _origins = <String, ({String title, int number, int count})>{};
  final _bookQuery = TextEditingController();
  late final List<String?> _choices;
  List<String?>? _picking;
  String? _origin;
  late List<GlossaryUploadTerm> _shown = widget.terms;
  List<GlossaryUploadTerm>? _review;
  Timer? _timer;
  bool _disabledOnly = false;
  late final _hasDisabled = widget.terms.any((term) => !term.enabled);

  bool get _active =>
      mounted && widget.current() && ModalRoute.isCurrentOf(context) == true;

  @override
  void initState() {
    super.initState();
    // Number books once in first-appearance order, independent of filters.
    var number = 0;
    for (final term in widget.terms) {
      final key = term.bookKey;
      final old = _origins[key];
      _origins[key] = (
        title: old?.title ?? term.bookTitle,
        number: old?.number ?? (key == 'global' ? 0 : ++number),
        count: (old?.count ?? 0) + 1,
      );
    }
    _choices = [
      null,
      if (_origins.containsKey('global')) 'global',
      ..._origins.keys.where((key) => key != 'global'),
    ];
  }

  @override
  void dispose() {
    _timer?.cancel();
    _bookQuery.dispose();
    _query.dispose();
    super.dispose();
  }

  String _originName(AppStrings s, String? key, {String? title}) {
    if (key == null) return s.libraryCareGlossaryAllTerms;
    if (key == 'global') return s.libraryCareGlossaryGlobalTerms;
    final book = _origins[key]!;
    final name = title ?? book.title;
    return s.communityPair(
      s.libraryCarePreviewNumber(book.number),
      name.trim().isEmpty ? s.unknown : '\u2068$name\u2069',
    );
  }

  void _pickOrigin() {
    if (!_active || _review != null || _picking != null) return;
    FocusScope.of(context).unfocus();
    if (_timer != null) _filter();
    _bookQuery.clear();
    setState(() => _picking = _choices);
  }

  void _findOrigin(String value) {
    if (!_active || _picking == null) return;
    final query = value.trim().toLowerCase();
    final s = context.l10n;
    setState(() {
      _picking = query.isEmpty
          ? _choices
          : _choices
                .where((key) {
                  final title = _origins[key]?.title;
                  final name =
                      key == 'global' || title == null || title.trim().isEmpty
                      ? _originName(s, key)
                      : title;
                  return name.toLowerCase().contains(query);
                })
                .toList(growable: false);
    });
  }

  void _choose(String? key) {
    if (!_active || _picking == null || !_picking!.contains(key)) return;
    FocusScope.of(context).unfocus();
    _picking = null;
    _origin = key;
    _filter();
  }

  void _filter() {
    _timer?.cancel();
    if (!mounted || !widget.current() || _review != null || _picking != null) {
      return;
    }
    final query = _query.text.trim().toLowerCase();
    setState(() {
      _timer = null;
      _shown = query.isEmpty && !_disabledOnly && _origin == null
          ? widget.terms
          : widget.terms
                .where((term) {
                  if (_origin != null && term.bookKey != _origin) return false;
                  if (_disabledOnly && term.enabled) return false;
                  return query.isEmpty ||
                      term.sourceTerm.toLowerCase().contains(query) ||
                      term.targetTerm.toLowerCase().contains(query) ||
                      term.bookTitle.toLowerCase().contains(query) ||
                      term.notes.toLowerCase().contains(query);
                })
                .toList(growable: false);
    });
  }

  void _typed(String value) {
    if (!_active || _review != null || _picking != null) return;
    _timer?.cancel();
    if (value.trim().isEmpty || widget.terms.length <= 80) {
      _filter();
    } else {
      setState(
        () => _timer = Timer(const Duration(milliseconds: 200), _filter),
      );
    }
  }

  void _reviewSelected() {
    if (!_active ||
        _timer != null ||
        _review != null ||
        _picking != null ||
        _selected.isEmpty) {
      return;
    }
    FocusScope.of(context).unfocus();
    // Always review the complete selection in the order supplied by the engine.
    setState(() {
      _review = widget.terms
          .where((t) => _selected.contains(t.id))
          .toList(growable: false);
    });
  }

  void _edit() {
    if (!_active) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _picking = null;
      _review = null;
    });
  }

  void _approve() {
    final terms = _review;
    if (!_active || terms == null || terms.isEmpty) return;
    Navigator.pop(context, List<String>.unmodifiable(terms.map((t) => t.id)));
  }

  Widget _originTile(AppStrings s, String? key, {bool picker = false}) {
    final count = key == null ? widget.terms.length : _origins[key]!.count;
    final selected = picker && _origin == key;
    return ListTile(
      selected: selected,
      leading: Icon(
        picker ? Icons.menu_book_outlined : Icons.filter_list_rounded,
      ),
      title: Text(_originName(s, key)),
      subtitle: Text(
        picker
            ? s.libraryCareGlossaryTermCount(count)
            : s.communityPair(
                s.libraryCareGlossaryOrigin,
                s.libraryCareGlossaryTermCount(count),
              ),
      ),
      trailing: picker
          ? (selected ? const Icon(Icons.check_rounded) : null)
          : const Icon(Icons.expand_more_rounded),
      onTap: picker ? () => _choose(key) : _pickOrigin,
    );
  }

  Widget _toggleMatches(AppStrings s) {
    final matches = _shown;
    final all = matches.every((term) => _selected.contains(term.id));
    return TextButton(
      onPressed: () {
        if (!_active ||
            _timer != null ||
            _review != null ||
            _picking != null ||
            !identical(matches, _shown)) {
          return;
        }
        setState(() {
          final ids = matches.map((term) => term.id);
          if (all) {
            _selected.removeAll(ids);
          } else {
            _selected.addAll(ids);
          }
        });
      },
      child: Text(
        identical(matches, widget.terms)
            ? (all ? s.deselectAll : s.selectAll)
            : (all
                  ? s.libraryCareGlossaryDeselectMatches(matches.length)
                  : s.bookFlowSelectMatches(matches.length)),
      ),
    );
  }

  Widget _heading(AppStrings s) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(s.communitySignedIn('\u2068${widget.account}\u2069')),
      Text(widget.destination, textDirection: TextDirection.ltr),
      const SizedBox(height: Space.md),
      if (_review != null)
        Text(s.libraryCareGlossaryConsent)
      else if (_picking != null) ...[
        if (_origins.length > 12)
          _RuleSearchField(
            controller: _bookQuery,
            books: true,
            label: s.bookTitle,
            onChanged: _findOrigin,
            onSubmitted: _findOrigin,
          ),
        if (_picking!.isEmpty) Text(s.noResultsFound),
      ] else ...[
        Text(s.libraryCareGlossaryScope),
        if (_origins.length > 1) _originTile(s, _origin),
        const SizedBox(height: Space.md),
        _RuleSearchField(
          controller: _query,
          label: s.libraryCareGlossarySearch,
          onChanged: _typed,
          onSubmitted: (_) => _filter(),
        ),
        Wrap(
          spacing: Space.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_hasDisabled)
              FilterChip(
                label: Text(s.disabled),
                selected: _disabledOnly,
                onSelected: (value) {
                  if (!_active || _picking != null || _review != null) return;
                  _disabledOnly = value;
                  _filter();
                },
              ),
            if (_timer == null && _shown.isNotEmpty) _toggleMatches(s),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: _timer != null
              ? const LinearProgressIndicator()
              : Semantics(
                  liveRegion: true,
                  child: Text(
                    _shown.isEmpty
                        ? s.noResultsFound
                        : s.libraryCareRuleMatches(
                            s.formatNumber(_shown.length),
                            s.formatNumber(widget.terms.length),
                          ),
                  ),
                ),
        ),
      ],
    ],
  );

  Widget _row(AppStrings s, GlossaryUploadTerm term) {
    final title = Text(s.communityPair(s.readingRuleTerm, term.sourceTerm));
    final type =
        TermType.values.asNameMap()[term.termType]?.label(s) ?? term.termType;
    final details = Text(
      [
        s.communityPair(s.translation, term.targetTerm),
        if (term.notes.isNotEmpty)
          s.communityPair(s.readingRuleNotes, term.notes),
        _originName(s, term.bookKey, title: term.bookTitle),
        if (term.bookKey == 'global' && term.bookTitle.isNotEmpty)
          s.communityPair(s.bookTitle, term.bookTitle),
        if (_review == null)
          s.communityPair(type, term.enabled ? s.enabled : s.disabled)
        else
          type,
      ].join('\n'),
    );
    if (_review != null) {
      return ListTile(key: ValueKey(term.id), title: title, subtitle: details);
    }
    return CheckboxListTile(
      key: ValueKey(term.id),
      title: title,
      subtitle: details,
      value: _selected.contains(term.id),
      onChanged: _timer != null
          ? null
          : (value) {
              if (!_active ||
                  _review != null ||
                  _timer != null ||
                  _picking != null ||
                  !_shown.contains(term)) {
                return;
              }
              setState(() {
                if (value == true) {
                  _selected.add(term.id);
                } else {
                  _selected.remove(term.id);
                }
              });
            },
    );
  }

  Widget _actions(AppStrings s) {
    final chosen = _review;
    final visible = _shown;
    final hidden = chosen != null || _selected.isEmpty
        ? 0
        : _selected.length -
              visible.where((term) => _selected.contains(term.id)).length;
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Space.md,
      children: [
        if (chosen != null) ...[
          FilledButton(onPressed: _approve, child: Text(s.cloudUpload)),
          Text(s.downloadSelectionCount(s.formatNumber(chosen.length))),
          TextButton(onPressed: _edit, child: Text(s.edit)),
        ] else ...[
          Semantics(
            liveRegion: true,
            child: Text(
              [
                s.downloadSelectionCount(s.formatNumber(_selected.length)),
                if (hidden > 0) s.libraryCarePeerHidden(hidden),
              ].join('\n'),
            ),
          ),
          if (_picking != null)
            TextButton(
              onPressed: _edit,
              child: Text(s.libraryCareReturnToMatches),
            )
          else ...[
            if (hidden > 0)
              TextButton(
                onPressed: _timer != null
                    ? null
                    : () {
                        if (!_active ||
                            _timer != null ||
                            _picking != null ||
                            _review != null ||
                            !identical(visible, _shown)) {
                          return;
                        }
                        setState(
                          () => _selected.retainAll(
                            visible.map((term) => term.id),
                          ),
                        );
                      },
                child: Text(s.libraryCareGlossaryClearHidden),
              ),
            FilledButton(
              onPressed: _timer == null && _selected.isNotEmpty
                  ? _reviewSelected
                  : null,
              child: Text(s.libraryCareGlossaryReviewSelected),
            ),
          ],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.current()) return const SizedBox.shrink();
    final s = context.l10n;
    final terms = _review ?? _shown;
    final choices = _picking;
    final selecting = choices == null && _review == null;
    return PopScope<List<String>>(
      canPop: selecting,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _edit();
      },
      child: Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: selecting
                ? const CloseButton()
                : BackButton(onPressed: _edit),
            title: Text(
              choices != null
                  ? s.libraryCareGlossaryOrigin
                  : selecting
                  ? s.libraryCareSavedGlossary
                  : s.libraryCareGlossaryReviewSelected,
            ),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: LayoutBuilder(
                  builder: (context, box) => Column(
                    children: [
                      Expanded(
                        child: CustomScrollView(
                          key: selecting
                              ? const PageStorageKey<String>(
                                  'glossary-selection',
                                )
                              : choices != null
                              ? const ValueKey('glossary-origins')
                              : ObjectKey(_review),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.all(Space.md),
                                child: _heading(s),
                              ),
                            ),
                            if (choices != null && choices.isNotEmpty)
                              SliverSettingsGroup(
                                itemCount: choices.length,
                                itemBuilder: (_, index) => _originTile(
                                  s,
                                  choices[index],
                                  picker: true,
                                ),
                              )
                            else if (choices == null && terms.isNotEmpty)
                              SliverSettingsGroup(
                                itemCount: terms.length,
                                itemBuilder: (_, index) =>
                                    _row(s, terms[index]),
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
                          primary: false,
                          padding: const EdgeInsets.all(Space.sm),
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
      ),
    );
  }
}
