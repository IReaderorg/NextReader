part of 'list.dart';

class _SourceEditor extends StatefulWidget {
  const _SourceEditor({
    required this.editor,
    required this.initial,
    required this.wizard,
  });
  final AuthorSources editor;
  final RuleDraft initial;
  final bool wizard;
  @override
  State<_SourceEditor> createState() => _SourceEditorState();
}

class _SourceEditorState extends State<_SourceEditor>
    with SingleTickerProviderStateMixin {
  late RuleDraft _draft = widget.initial;
  late final TabController _tabs = TabController(
    length: RuleSection.values.length,
    vsync: this,
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _json() async {
    final result = await _importRules(context, widget.editor, draft: _draft);
    if (!mounted || result == null) return;
    setState(() {
      _draft = result;
      _error = null;
      _tabs.index = 0;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await widget.editor.save(_draft);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      final missing = _draft.missing.firstOrNull;
      if (missing != null) _tabs.animateTo(missing.section.index);
      setState(() {
        _saving = false;
        _error = message(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_draft.original != null ? 'Edit Source' : l.createSource),
          actions: [
            IconButton(
              tooltip: l.viewImportJson,
              icon: const Icon(Icons.code),
              onPressed: _saving ? null : _json,
            ),
            IconButton(
              tooltip: l.save,
              icon: const Icon(Icons.save_outlined),
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
        body: SourceBody(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_saving) const LinearProgressIndicator(),
              if (_error != null)
                ColoredBox(
                  color: theme.colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(Space.md),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ReaderTabs(
                controller: _tabs,
                tabs: [
                  for (final section in RuleSection.values)
                    Tab(text: section.label),
                ],
              ),
              Expanded(
                child: AbsorbPointer(
                  absorbing: _saving,
                  child: TabBarView(
                    key: ObjectKey(_draft),
                    controller: _tabs,
                    children: [
                      for (final section in RuleSection.values)
                        _FormPage(
                          draft: _draft,
                          section: section,
                          validate: _error != null,
                          refresh: () => setState(() {}),
                        ),
                    ],
                  ),
                ),
              ),
              if (widget.wizard)
                ListenableBuilder(
                  listenable: _tabs,
                  builder: (context, _) {
                    final current = _tabs.index;
                    final last = current == _tabs.length - 1;
                    return Padding(
                      padding: const EdgeInsets.all(Space.md),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: Space.sm,
                        runSpacing: Space.xs,
                        children: [
                          if (current > 0)
                            TextButton(
                              onPressed: () => _tabs.animateTo(current - 1),
                              child: Text(l.back),
                            ),
                          Text('${current + 1} / ${_tabs.length}'),
                          FilledButton(
                            onPressed: _saving
                                ? null
                                : last
                                ? _save
                                : () => _tabs.animateTo(current + 1),
                            child: Text(last ? l.save : l.next),
                          ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}
