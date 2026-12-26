part of 'settings_page.dart';

/// Read-only view of the saved terms. The engine resolves current book
/// titles and the signed-in account when the upload is approved.
class _GlossaryReview extends StatefulWidget {
  const _GlossaryReview({
    required this.destination,
    required this.terms,
    required this.current,
  });

  final String destination;
  final List<TextRule> terms;
  final bool Function() current;

  @override
  State<_GlossaryReview> createState() => _GlossaryReviewState();
}

class _GlossaryReviewState extends State<_GlossaryReview> {
  final _query = TextEditingController();
  late List<TextRule> _shown = widget.terms;
  Timer? _timer;
  bool _disabledOnly = false;
  late final _hasDisabled = widget.terms.any((term) => !term.enabled);

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _filter() {
    _timer?.cancel();
    if (!mounted || !widget.current()) return;
    final query = _query.text.trim().toLowerCase();
    setState(() {
      _timer = null;
      _shown = query.isEmpty && !_disabledOnly
          ? widget.terms
          : widget.terms.where((term) {
              if (_disabledOnly && term.enabled) return false;
              return query.isEmpty ||
                  term.source.toLowerCase().contains(query) ||
                  term.target.toLowerCase().contains(query) ||
                  term.note.toLowerCase().contains(query);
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

  Widget _heading(AppStrings s) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(s.readingRuleSyncHint),
      Text(widget.destination, textDirection: TextDirection.ltr),
      const SizedBox(height: Space.md),
      Text(s.libraryCareGlossaryScope),
      const SizedBox(height: Space.md),
      _RuleSearchField(
        controller: _query,
        onChanged: _typed,
        onSubmitted: (_) => _filter(),
      ),
      if (_hasDisabled)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilterChip(
            label: Text(s.disabled),
            selected: _disabledOnly,
            onSelected: (value) {
              _disabledOnly = value;
              _filter();
            },
          ),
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
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.current()) return const SizedBox.shrink();
    final s = context.l10n;
    final terms = _shown;
    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          leading: const CloseButton(),
          title: Text(s.libraryCareSavedGlossary),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: LayoutBuilder(builder: (context, box) => Column(
                children: [
                  Expanded(
                    child: CustomScrollView(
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
                            itemBuilder: (_, index) {
                              final term = terms[index];
                              return ListTile(
                                key: ValueKey(term.id),
                                title: Text(s.communityPair(s.readingRuleTerm, term.source)),
                                subtitle: Text([
                                  s.communityPair(s.translation, term.target),
                                  if (term.note.isNotEmpty)
                                    s.communityPair(s.readingRuleNotes, term.note),
                                  s.communityPair(
                                    term.type.label(s),
                                    term.enabled ? s.enabled : s.disabled,
                                  ),
                                  term.bookId == null
                                      ? s.categoryRuleAllBooks
                                      : s.readingRuleBook(term.bookId!),
                                ].join('\n')),
                              );
                            },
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
                      child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: Space.md,
                      children: [
                        Text(s.libraryCareGlossaryTotal(widget.terms.length)),
                        FilledButton(
                          onPressed: _timer != null ? null : () {
                            if (_timer == null && widget.current() &&
                                ModalRoute.isCurrentOf(context) == true) {
                              Navigator.pop(context, true);
                            }
                          },
                          child: Text(s.continueAction),
                        ),
                      ],
                      ),
                    ),
                  ),
                ],
              )),
            ),
          ),
        ),
      ),
    );
  }
}
