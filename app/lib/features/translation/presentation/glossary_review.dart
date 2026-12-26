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
  late List<GlossaryUploadTerm> _shown = widget.terms;
  List<GlossaryUploadTerm>? _review;
  Timer? _timer;
  bool _disabledOnly = false;
  late final _hasDisabled = widget.terms.any((term) => !term.enabled);

  bool get _active => mounted && widget.current() &&
      ModalRoute.isCurrentOf(context) == true;

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _filter() {
    _timer?.cancel();
    if (!mounted || !widget.current() || _review != null) return;
    final query = _query.text.trim().toLowerCase();
    setState(() {
      _timer = null;
      _shown = query.isEmpty && !_disabledOnly
          ? widget.terms
          : widget.terms.where((term) {
              if (_disabledOnly && term.enabled) return false;
              return query.isEmpty ||
                  term.sourceTerm.toLowerCase().contains(query) ||
                  term.targetTerm.toLowerCase().contains(query) ||
                  term.bookTitle.toLowerCase().contains(query) ||
                  term.notes.toLowerCase().contains(query);
            }).toList(growable: false);
    });
  }

  void _typed(String value) {
    _timer?.cancel();
    if (value.trim().isEmpty || widget.terms.length <= 80) {
      _filter();
    } else {
      setState(() => _timer = Timer(const Duration(milliseconds: 200), _filter));
    }
  }

  void _reviewSelected() {
    if (!_active || _timer != null || _review != null || _selected.isEmpty) return;
    FocusScope.of(context).unfocus();
    // Always review the complete selection in the order supplied by the engine.
    setState(() {
      _review = widget.terms.where((t) => _selected.contains(t.id)).toList(
        growable: false,
      );
    });
  }

  void _edit() {
    if (_active) setState(() => _review = null);
  }

  void _approve() {
    final terms = _review;
    if (!_active || terms == null || terms.isEmpty) return;
    Navigator.pop(context, List<String>.unmodifiable(terms.map((t) => t.id)));
  }

  Widget _heading(AppStrings s) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(s.communitySignedIn('\u2068${widget.account}\u2069')),
      Text(widget.destination, textDirection: TextDirection.ltr),
      const SizedBox(height: Space.md),
      if (_review != null)
        Text(s.libraryCareGlossaryConsent)
      else ...[
        Text(s.libraryCareGlossaryScope),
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
                  _disabledOnly = value;
                  _filter();
                },
              ),
            if (_timer == null && _shown == widget.terms)
              TextButton(
                onPressed: () {
                  if (!_active || _timer != null || _review != null ||
                      _shown != widget.terms) return;
                  setState(() {
                    if (_selected.length == widget.terms.length) {
                      _selected.clear();
                    } else {
                      _selected.addAll(widget.terms.map((term) => term.id));
                    }
                  });
                },
                child: Text(_selected.length == widget.terms.length
                    ? s.deselectAll
                    : s.selectAll),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: _timer != null
              ? const LinearProgressIndicator()
              : Semantics(
                  liveRegion: true,
                  child: Text(_shown.isEmpty
                      ? s.noResultsFound
                      : s.libraryCareRuleMatches(
                          s.formatNumber(_shown.length),
                          s.formatNumber(widget.terms.length),
                        )),
                ),
        ),
      ],
    ],
  );

  Widget _row(AppStrings s, GlossaryUploadTerm term) {
    final title = Text(s.communityPair(s.readingRuleTerm, term.sourceTerm));
    final type = TermType.values.asNameMap()[term.termType]?.label(s) ?? term.termType;
    final details = Text([
      s.communityPair(s.translation, term.targetTerm),
      if (term.notes.isNotEmpty) s.communityPair(s.readingRuleNotes, term.notes),
      if (term.bookKey == 'global') s.categoryRuleAllBooks,
      if (term.bookTitle.isNotEmpty || term.bookKey != 'global')
        s.communityPair(s.bookTitle, term.bookTitle.isEmpty ? s.unknown : term.bookTitle),
      if (_review == null)
        s.communityPair(type, term.enabled ? s.enabled : s.disabled)
      else
        type,
    ].join('\n'));
    if (_review != null) {
      return ListTile(key: ValueKey(term.id), title: title, subtitle: details);
    }
    return CheckboxListTile(
      key: ValueKey(term.id),
      title: title,
      subtitle: details,
      value: _selected.contains(term.id),
      onChanged: (value) {
        if (!_active || _review != null || _timer != null) return;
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
    final hidden = chosen != null || _timer != null ? 0 :
        _selected.length - _shown.where((term) => _selected.contains(term.id)).length;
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
            child: Text([
              s.downloadSelectionCount(s.formatNumber(_selected.length)),
              if (hidden > 0) s.recoveryHiddenSelected(hidden),
            ].join('\n')),
          ),
          FilledButton(
            onPressed: _timer == null && _selected.isNotEmpty ? _reviewSelected : null,
            child: Text(s.libraryCareGlossaryReviewSelected),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.current()) return const SizedBox.shrink();
    final s = context.l10n;
    final terms = _review ?? _shown;
    return PopScope<List<String>>(
      canPop: _review == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _edit();
      },
      child: Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: _review == null ? const CloseButton() : BackButton(onPressed: _edit),
            title: Text(_review == null
                ? s.libraryCareSavedGlossary
                : s.libraryCareGlossaryReviewSelected),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: LayoutBuilder(builder: (context, box) => Column(
                  children: [
                    Expanded(
                      child: CustomScrollView(
                        key: _review == null
                            ? const PageStorageKey<String>('glossary-selection')
                            : ObjectKey(_review),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.all(Space.md),
                              child: _heading(s),
                            ),
                          ),
                          if (_timer == null && terms.isNotEmpty)
                            SliverSettingsGroup(
                              itemCount: terms.length,
                              itemBuilder: (_, index) => _row(s, terms[index]),
                            ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: box.maxHeight * .42),
                      child: SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.all(Space.sm),
                        child: _actions(s),
                      ),
                    ),
                  ],
                )),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
