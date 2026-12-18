import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';
import '../reviews_service.dart';

typedef _CollectionsState = ({
  List<Collection> items,
  Map<int, int> counts,
  List<CategoryAutoRule> rules,
  Map<SmartCategory, int> smartCounts,
});

class CollectionsSheet extends StatefulWidget {
  const CollectionsSheet({
    super.key,
    required this.library,
    this.bookId,
    this.rulesStore,
  });
  final LibraryRepository library;
  final int? bookId;
  final CategoryRulesStore? rulesStore;
  @override
  State<CollectionsSheet> createState() => _CollectionsSheetState();
}

class _CollectionsSheetState extends State<CollectionsSheet> {
  final name = TextEditingController();
  late final CategoryRulesStore _rulesStore =
      widget.rulesStore ?? categoryRulesStore;
  bool busy = false;
  late Future<_CollectionsState> state;
  final checked = <int>{};

  Future<_CollectionsState> _load() async {
    final items = await widget.library.collections();
    final counts = <int, int>{};
    final categorized = <int>{};
    for (final c in items) {
      final members = await widget.library.members(c.id);
      counts[c.id] = members.length;
      categorized.addAll(members);
    }
    if (widget.bookId != null) {
      checked.clear();
      checked.addAll(await widget.library.bookCollections(widget.bookId!));
    }
    final rules = await _rulesStore.loadRules();
    final smartCounts = <SmartCategory, int>{};
    if (widget.bookId == null) {
      final books = await widget.library.books();
      for (final smart in SmartCategory.values) {
        smartCounts[smart] = books
            .where((b) => smart.matches(b, categorizedIds: categorized))
            .length;
      }
    }
    return (
      items: items,
      counts: counts,
      rules: rules,
      smartCounts: smartCounts,
    );
  }

  @override
  void initState() {
    super.initState();
    state = _load();
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<bool> _update(Future<void> Function() action) async {
    if (busy) return false;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) {
        setState(() {
          state = _load();
        });
      }
      return true;
    } catch (_) {
      if (mounted) {
        notify(
          context,
          'Could not change this category. Check the name and try again.',
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _create() async {
    final text = name.text.trim();
    if (text.isEmpty) return;
    await _update(() async {
      await widget.library.createCollection(text, bookId: widget.bookId);
      if (mounted) name.clear();
    });
  }

  Future<void> _remove(Collection c) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete “${c.name}”?'),
        content: const Text('The books will stay in your library.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) {
      final deleted = await _update(() async {
        await widget.library.deleteCollection(c.id);
        await _rulesStore.deleteForCategory(c.id);
      });
      if (mounted && deleted) Navigator.pop(context, Collection.all);
    }
  }

  Future<void> _editRule(Collection c, CategoryAutoRule? existing) async {
    final result =
        await showDialog<
          ({String action, CategoryRuleKind kind, String value})
        >(
          context: context,
          builder: (_) =>
              _AutoRuleDialog(categoryName: c.name, existing: existing),
        );
    if (!mounted || result == null) return;
    if (result.action == 'delete' && existing != null) {
      await _update(() => _rulesStore.deleteRule(existing.id));
      if (mounted) notify(context, 'Auto-rule removed.');
      return;
    }
    if (result.action == 'save') {
      final rule = CategoryAutoRule(
        id:
            existing?.id ??
            'rule_${c.id}_${DateTime.now().microsecondsSinceEpoch}',
        categoryId: c.id,
        kind: result.kind,
        value: result.value,
      );
      await _update(() => _rulesStore.saveRule(rule));
      if (mounted) notify(context, 'Auto-rule saved for ${c.name}.');
    }
  }

  Future<void> _applyRules(List<CategoryAutoRule> rules) async {
    late ({int assigned, int rulesEvaluated}) report;
    final ok = await _update(() async {
      report = await applyCategoryRules(widget.library, rules);
    });
    if (ok && mounted) {
      notify(
        context,
        report.assigned == 0
            ? 'All matching books are already categorized.'
            : 'Assigned ${report.assigned} book(s) using ${report.rulesEvaluated} rule(s).',
      );
    }
  }

  static String _ruleKindLabel(CategoryRuleKind kind) => switch (kind) {
    CategoryRuleKind.titleContains => 'Title contains',
    CategoryRuleKind.authorContains => 'Author contains',
    CategoryRuleKind.favoritesOnly => 'Favorites',
    CategoryRuleKind.downloadedOnly => 'Downloaded',
    CategoryRuleKind.finishedOnly => 'Finished',
    CategoryRuleKind.minChapters => 'Min chapters',
  };

  @override
  Widget build(BuildContext context) {
    final id = widget.bookId;
    final colors = Theme.of(context).colorScheme;
    return ListView(
      shrinkWrap: true,
      padding: Space.sheet,
      children: [
        Text(
          id == null ? 'Categories' : 'Organize book',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: Space.lg),
        TextField(
          controller: name,
          maxLength: 80,
          onSubmitted: (_) => _create(),
          decoration: InputDecoration(
            hintText: 'New category',
            counterText: '',
            suffixIcon: IconButton(
              tooltip: 'Create category',
              icon: const Icon(Icons.add_rounded),
              onPressed: busy ? null : _create,
            ),
          ),
        ),
        const SizedBox(height: Space.md),
        if (id == null)
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: const Text('All books'),
            onTap: () => Navigator.pop(context, Collection.all),
          ),
        FutureBuilder<_CollectionsState>(
          future: state,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return TextButton(
                onPressed: () => setState(() {
                  state = _load();
                }),
                child: const Text('Try again'),
              );
            }
            final data = snapshot.data;
            if (data == null) return const LinearProgressIndicator();
            final ruleByCategory = <int, CategoryAutoRule>{
              for (final r in data.rules) r.categoryId: r,
            };
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (id == null && data.rules.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: Space.sm),
                    child: FilledButton.tonalIcon(
                      onPressed: busy ? null : () => _applyRules(data.rules),
                      icon: const Icon(Icons.auto_fix_high_rounded),
                      label: Text(
                        'Apply ${data.rules.length} auto-${data.rules.length == 1 ? 'rule' : 'rules'}',
                      ),
                    ),
                  ),
                ],
                for (final c in data.items)
                  if (id == null)
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              c.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.surfaceContainerHighest,
                              borderRadius: Space.pill,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 1,
                              ),
                              child: Text(
                                '${data.counts[c.id] ?? 0}',
                                style: Theme.of(context).textTheme.labelSmall,
                              ),
                            ),
                          ),
                        ],
                      ),
                      subtitle: ruleByCategory[c.id] == null
                          ? null
                          : Text(
                              ruleByCategory[c.id]!.describe(),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(color: colors.primary),
                            ),
                      onTap: () => Navigator.pop(context, c),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              Icons.auto_fix_high_rounded,
                              color: ruleByCategory.containsKey(c.id)
                                  ? colors.primary
                                  : null,
                            ),
                            tooltip: 'Auto-rule',
                            onPressed: busy
                                ? null
                                : () => _editRule(c, ruleByCategory[c.id]),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline),
                            tooltip: 'Delete category',
                            onPressed: () => _remove(c),
                          ),
                        ],
                      ),
                    )
                  else
                    CheckboxListTile(
                      title: Text(c.name),
                      value: checked.contains(c.id),
                      onChanged: busy
                          ? null
                          : (value) => _update(
                              () => widget.library.assign(
                                c.id,
                                id,
                                value ?? false,
                              ),
                            ),
                    ),
                if (id == null) ...[
                  const SizedBox(height: Space.sm),
                  const SectionHeader('Smart categories'),
                  Wrap(
                    spacing: Space.sm,
                    runSpacing: Space.xs,
                    children: [
                      for (final smart in SmartCategory.values)
                        ActionChip(
                          label: Text(
                            '${smart.name} (${data.smartCounts[smart] ?? 0})',
                          ),
                          onPressed: () =>
                              Navigator.pop(context, smart.collection),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: Space.md),
        FilledButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

class _AutoRuleDialog extends StatefulWidget {
  const _AutoRuleDialog({required this.categoryName, this.existing});
  final String categoryName;
  final CategoryAutoRule? existing;

  @override
  State<_AutoRuleDialog> createState() => _AutoRuleDialogState();
}

class _AutoRuleDialogState extends State<_AutoRuleDialog> {
  late CategoryRuleKind _kind =
      widget.existing?.kind ?? CategoryRuleKind.titleContains;
  late final _value = TextEditingController(text: widget.existing?.value ?? '');
  String? _error;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final needsText =
        _kind == CategoryRuleKind.titleContains ||
        _kind == CategoryRuleKind.authorContains ||
        _kind == CategoryRuleKind.minChapters;
    return AlertDialog(
      title: Text('Auto-rule for ${widget.categoryName}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final option in CategoryRuleKind.values)
                  ChoiceChip(
                    label: Text(_CollectionsSheetState._ruleKindLabel(option)),
                    selected: _kind == option,
                    onSelected: (_) => setState(() {
                      _kind = option;
                      _error = null;
                    }),
                  ),
              ],
            ),
            if (needsText) ...[
              const SizedBox(height: Space.md),
              TextField(
                controller: _value,
                keyboardType: _kind == CategoryRuleKind.minChapters
                    ? TextInputType.number
                    : TextInputType.text,
                decoration: InputDecoration(
                  labelText: switch (_kind) {
                    CategoryRuleKind.titleContains => 'Title keyword',
                    CategoryRuleKind.authorContains => 'Author keyword',
                    CategoryRuleKind.minChapters => 'Minimum chapters',
                    _ => '',
                  },
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (
              action: 'delete',
              kind: _kind,
              value: _value.text.trim(),
            )),
            child: const Text('Remove rule'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final trimmed = _value.text.trim();
            if ((_kind == CategoryRuleKind.titleContains ||
                    _kind == CategoryRuleKind.authorContains) &&
                trimmed.isEmpty) {
              setState(() => _error = 'Enter a keyword to match.');
              return;
            }
            if (_kind == CategoryRuleKind.minChapters) {
              final parsed = int.tryParse(trimmed);
              if (parsed == null || parsed <= 0) {
                setState(() => _error = 'Enter a positive chapter count.');
                return;
              }
            }
            Navigator.pop(context, (
              action: 'save',
              kind: _kind,
              value: trimmed,
            ));
          },
          child: const Text('Save rule'),
        ),
      ],
    );
  }
}
