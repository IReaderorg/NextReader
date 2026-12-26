part of 'settings_page.dart';

typedef _RuleChange = ({bool enabled, List<String> ids});

String _ruleDetail(TextRule entry, AppStrings s) => [
  if (entry.kind == RuleKind.filter)
    s.readingRuleRemoveLines
  else if (entry.target.isEmpty)
    s.readingRuleRemoveMatches
  else
    entry.target,
  if (entry.kind == RuleKind.glossary) entry.type.label(s),
  if (entry.isRegex) s.readingRuleRegex,
  if (entry.matchCase) s.readingRuleMatchCase,
  if (entry.note.isNotEmpty) entry.note,
].join(' · ');

class _RuleSelection extends StatefulWidget {
  const _RuleSelection({
    required this.matches,
    required this.bookTitle,
    required this.filters,
  });

  final List<TextRule> matches;
  final String? bookTitle;
  final (String, bool?, TermType?) filters;

  @override
  State<_RuleSelection> createState() => _RuleSelectionState();
}

class _RuleSelectionState extends State<_RuleSelection> {
  final _selected = <String>{};
  bool? _target;
  late List<TextRule> _rows = widget.matches;

  void _edit() => setState(() {
    _target = null;
    _rows = widget.matches;
  });

  void _review(bool enabled) {
    if (_target != null) return;
    final affected = widget.matches
        .where((row) => row.enabled != enabled && _selected.contains(row.id))
        .toList(growable: false);
    if (affected.isEmpty) return;
    setState(() {
      _target = enabled;
      _rows = affected;
    });
  }

  void _apply() {
    final target = _target;
    if (target == null ||
        _rows.isEmpty ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    Navigator.pop<_RuleChange>(context, (
      enabled: target,
      ids: List<String>.unmodifiable(_rows.map((entry) => entry.id)),
    ));
  }

  Widget _heading(AppStrings s) {
    final first = widget.matches.first;
    final (query, enabled, type) = widget.filters;
    final all = _selected.length == widget.matches.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          [
            switch (first.kind) {
              RuleKind.glossary => s.glossary,
              RuleKind.replacement => s.readingRuleReplacements,
              RuleKind.filter => s.readingRuleFilters,
            },
            if (first.bookId == null)
              s.libraryCareGlobalRules
            else ...[
              s.readingRuleBookOnly,
              if (widget.bookTitle?.isNotEmpty == true) widget.bookTitle!,
              s.readingRuleBook(first.bookId!),
            ],
            if (enabled != null) enabled ? s.enabled : s.disabled,
            if (type != null) type.label(s),
            if (query.trim().isNotEmpty) s.communityPair(s.search, query),
          ].join(' · '),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (_target == null)
          TextButton(
            onPressed: () => setState(() {
              if (all) {
                _selected.clear();
              } else {
                _selected.addAll(widget.matches.map((entry) => entry.id));
              }
            }),
            child: Text(
              all
                  ? s.deselectAll
                  : s.bookFlowSelectMatches(widget.matches.length),
            ),
          ),
      ],
    );
  }

  Widget _row(AppStrings s, TextRule rule) {
    final title = Text(rule.source);
    final details = _ruleDetail(rule, s);
    if (_target != null) {
      return ListTile(
        key: ValueKey(rule.id),
        title: title,
        subtitle: Text(details),
      );
    }
    return CheckboxListTile(
      key: ValueKey(rule.id),
      title: title,
      subtitle: Text(
        [rule.enabled ? s.enabled : s.disabled, details].join('\n'),
      ),
      value: _selected.contains(rule.id),
      onChanged: (value) => setState(() {
        if (value == true) {
          _selected.add(rule.id);
        } else {
          _selected.remove(rule.id);
        }
      }),
    );
  }

  Widget _actions(AppStrings s) {
    final target = _target;
    final disable = widget.matches
        .where((r) => r.enabled && _selected.contains(r.id))
        .length;
    final enable = _selected.length - disable;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: Space.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (target == null) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              s.downloadSelectionCount(s.formatNumber(_selected.length)),
            ),
          ),
          OutlinedButton(
            onPressed: enable == 0 ? null : () => _review(true),
            child: Text(s.libraryCareRuleReviewEnable(enable)),
          ),
          OutlinedButton(
            onPressed: disable == 0 ? null : () => _review(false),
            child: Text(s.libraryCareRuleReviewDisable(disable)),
          ),
        ] else ...[
          FilledButton(onPressed: _apply, child: Text(s.apply)),
          Semantics(
            liveRegion: true,
            child: Text(
              s.communityPair(
                target ? s.enable : s.disable,
                s.formatNumber(_rows.length),
              ),
            ),
          ),
          TextButton(onPressed: _edit, child: Text(s.edit)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final target = _target;
    final rows = _rows;
    return PopScope<_RuleChange>(
      canPop: target == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _edit();
      },
      child: Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            leading: target == null
                ? const CloseButton()
                : BackButton(onPressed: _edit),
            title: Text(
              target == null
                  ? s.libraryCareRuleSelection
                  : target
                  ? s.libraryCareRuleReviewEnable(_rows.length)
                  : s.libraryCareRuleReviewDisable(_rows.length),
            ),
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: LayoutBuilder(
                  builder: (context, box) => Column(
                    children: [
                      Expanded(
                        child: ListView.builder(
                          key: target == null
                              ? const PageStorageKey<String>('rule-selection')
                              : ObjectKey(rows),
                          padding: const EdgeInsets.all(Space.md),
                          itemCount: rows.length + 1,
                          itemBuilder: (_, i) =>
                              i == 0 ? _heading(s) : _row(s, rows[i - 1]),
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
