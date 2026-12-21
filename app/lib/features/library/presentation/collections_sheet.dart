import 'package:flutter/foundation.dart' show listEquals;
import 'package:nextreader/design/motion.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/category_rules.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';
import 'category_labels.dart';

class CollectionsSheet extends StatefulWidget {
  const CollectionsSheet({
    super.key,
    required this.library,
    this.bookId,
    this.selectedCategoryId,
    this.rulesStore,
  });
  final LibraryRepository library;
  final int? bookId;
  final int? selectedCategoryId;
  final CategoryRulesStore? rulesStore;

  @override
  State<CollectionsSheet> createState() => _CollectionsSheetState();
}

typedef _Overview = ({CategoryOverview data, CategoryOrder? order});
typedef _Message = String Function(AppStrings);

class _CollectionsSheetState extends State<CollectionsSheet> {
  final _name = TextEditingController();
  late CategoryRulesStore _store;
  Future<_Overview>? _overview;
  bool _busy = false;
  _Message? _message;
  bool _failed = false;

  void _bind() {
    final store =
        widget.rulesStore ?? AppServicesScope.maybeOf(context)!.categoryRules;
    if (_overview != null && identical(store, _store)) return;
    _store = store;
    _message = null;
    _overview = _load();
  }

  Future<_Overview> _load() async {
    final store = _store;
    final id = widget.bookId;
    final data = await store.overview(bookId: id);
    if (id != null || store is! CategoryOrderStore) {
      return (data: data, order: null);
    }
    try {
      final order = await store.categoryOrder();
      // A category might have been added while the overview was loading.
      // Never associate a gesture with the wrong ordered snapshot.
      final displayed = [for (final row in data.categories) row.category.id];
      if (listEquals(displayed, order.ids)) return (data: data, order: order);
    } catch (_) {
      // Keep category membership and rules usable on older hosts.
    }
    return (data: data, order: null);
  }

  Future<void> _saveOrder(CategoryOrder order, List<int> ids, bool showEmpty) async {
    final store = _store;
    final before = _overview;
    if (_busy || store is! CategoryOrderStore) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await store.reorderCategories(order, ids, showEmpty: showEmpty);
    } catch (_) {
      if (mounted && before == _overview) {
        _failed = true;
        _message = (s) => s.categoryOrderFailed;
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (before == _overview) _overview = _load();
        });
      }
    }
  }

  void _move(CategoryOrder order, int from, int to) {
    if (_busy || from == to || to < 0 || to >= order.ids.length) return;
    final next = List<int>.of(order.ids);
    final moved = next.removeAt(from);
    next.insert(to, moved);
    _saveOrder(order, next, order.showEmpty);
  }


  void _refresh() {
    final next = _load();
    setState(() {
      _overview = next;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(CollectionsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId != widget.bookId ||
        oldWidget.library != widget.library ||
        oldWidget.rulesStore != widget.rulesStore) {
      _overview = null;
      _bind();
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _update(
    Future<void> Function() action, {
    _Message? failure,
  }) async {
    if (_busy) return;
    final before = _overview;
    setState(() {
      _busy = true;
      _message = null;
      _failed = false;
    });
    try {
      await action();
      if (mounted && before == _overview) _refresh();
    } catch (error) {
      if (mounted && before == _overview) {
        setState(() {
          _failed = true;
          _message = error is CategoryRuleFailure
              ? error.issue.message
              : failure ?? (s) => s.categoryRuleChangeFailed;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    final text = _name.text.trim();
    if (text.isEmpty) return;
    await _update(() async {
      await widget.library.createCollection(text, bookId: widget.bookId);
      if (mounted && _name.text.trim() == text) _name.clear();
    });
  }

  Future<void> _remove(Collection category) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) {
        final strings = context.l10n;
        return AlertDialog(
          scrollable: true,
          title: Text(strings.categoryRuleConfirmDelete(category.name)),
          content: Text(strings.categoryRuleKeepBooks),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(strings.delete),
            ),
          ],
        );
      },
    );
    if (confirm != true || !mounted) return;
    await _update(() async {
      await widget.library.deleteCollection(category.id);
      if (mounted) {
        final selected = widget.selectedCategoryId;
        Navigator.pop(context, selected == null || selected == category.id ? Collection.all : null);
      }
    });
  }

  Future<void> _editRule(
    Collection category,
    CategoryAutoRule? existing,
  ) async {
    final before = _overview;
    final store = _store;
    final result = await showDialog<_Edit>(
      context: context,
      builder: (_) =>
          _AutoRuleDialog(category: category, existing: existing, store: store),
    );
    if (!mounted || before != _overview) return;
    setState(() {
      _failed = false;
      _message = switch (result) {
        _Edit.saved => (s) => s.categoryRuleSaved(category.name),
        _Edit.removed => (s) => s.categoryRuleRemoved,
        null => null,
      };
      // A competing edit may be why the user dismissed the dialog.
      _overview = _load();
    });
  }

  Future<void> _apply() => _update(() async {
    final report = await _store.applyRules();
    _message = (s) => report.assigned == 0
        ? s.categoryRuleNoChanges
        : s.categoryRuleApplied(report.assigned, report.rulesEvaluated);
  }, failure: (s) => s.categoryRuleApplyFailed);

  @override
  Widget build(BuildContext context) {
    final id = widget.bookId;
    final strings = context.l10n;
    final theme = Theme.of(context);
    return FutureBuilder<_Overview>(
      future: _overview,
      builder: (context, snapshot) {
        final data = snapshot.data?.data;
        final order = snapshot.data?.order;
        final source = _overview;
        final busy = _busy || snapshot.connectionState != ConnectionState.done;
        final categories = data?.categories ?? const <CategoryEntry>[];
        final rules = <int, List<CategoryAutoRule>>{};
        var active = 0;
        for (final rule in data?.rules ?? const <CategoryAutoRule>[]) {
          (rules[rule.categoryId] ??= []).add(rule);
          if (rule.enabled) active++;
        }
        final header = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              id == null ? strings.categories : strings.categoryRuleOrganize,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: Space.lg),
            TextField(
              controller: _name,
              maxLength: 80,
              onSubmitted: busy ? null : (_) => _create(),
              decoration: InputDecoration(
                hintText: strings.categoryRuleNewCategory,
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: strings.categoryRuleCreate,
                  icon: const Icon(Icons.add_rounded),
                  onPressed: busy ? null : _create,
                ),
              ),
            ),
            const SizedBox(height: Space.md),
            if (order != null)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(strings.categoryOrderEmpty),
                subtitle: Text(strings.categoryOrderHint),
                value: order.showEmpty,
                onChanged: busy ? null : (show) => _saveOrder(order, order.ids, show),
              )
            else if (!busy && id == null && data != null && _store is CategoryOrderStore)
              ListTile(
                title: Text(strings.categoryOrderFailed),
                trailing: TextButton(onPressed: _refresh, child: Text(strings.retry)),
              ),
            if (id == null)
              ListTile(
                leading: const Icon(Icons.library_books_outlined),
                title: Text(strings.categoryRuleAllBooks),
                onTap: _busy
                    ? null
                    : () => Navigator.pop(context, Collection.all),
              ),
            if (snapshot.hasError) ...[
              Text(strings.categoryRuleLoadFailed),
              TextButton(onPressed: _refresh, child: Text(strings.tryAgain)),
            ] else if (data == null)
              const LoadingBar(),
            if (id == null && active > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.sm),
                child: FilledButton.tonalIcon(
                  onPressed: busy ? null : _apply,
                  icon: const Icon(Icons.auto_fix_high_rounded),
                  label: Text(strings.categoryRuleApply(active)),
                ),
              ),
            if (_message case final message?)
              Semantics(
                liveRegion: true,
                child: Text(
                  message(strings),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: _failed
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                ),
              ),
          ],
        );
        final footer = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (id == null && data != null) ...[
                    const SizedBox(height: Space.sm),
                    SectionHeader(strings.categoryRuleSmart),
                    Wrap(
                      spacing: Space.sm,
                      runSpacing: Space.xs,
                      children: [
                        for (final smart in SmartCategory.values)
                          ActionChip(
                            label: Text(
                              strings.categoryRuleSmartCount(
                                smart.label(strings),
                                data.smartCounts[smart] ?? 0,
                              ),
                            ),
                            onPressed: _busy
                                ? null
                                : () => Navigator.pop(
                                    context,
                                    Collection(smart.id, smart.label(strings)),
                                  ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: Space.md),
                  FilledButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    child: Text(strings.done),
                  ),
                ],
              );

        Widget row(BuildContext context, int index) {
            final entry = categories[index];
            final category = entry.category;
            if (id != null) {
              return CheckboxListTile(
                title: Text(category.name),
                value: entry.checked,
                onChanged: busy
                    ? null
                    : (value) => _update(
                        () => widget.library.assign(
                          category.id,
                          id,
                          value ?? false,
                        ),
                      ),
              );
            }
            final assigned = rules[category.id] ?? const <CategoryAutoRule>[];
            final tile = _CategoryTile(
              handle: order == null || order.ids.length < 2
                  ? null
                  : ReorderableDragStartListener(
                      index: index,
                      enabled: !busy,
                      child: PopupMenuButton<int>(
                        enabled: !busy,
                        icon: const Icon(Icons.drag_handle_rounded),
                        tooltip: strings.categoryOrderMove,
                        onSelected: (to) {
                          if (mounted && _overview == source && !_busy) {
                            _move(order, index, to);
                          }
                        },
                        itemBuilder: (_) => [
                          if (index > 0)
                            PopupMenuItem(
                              value: index - 1,
                              child: Text(strings.readingRuleMoveUp),
                            ),
                          if (index < order.ids.length - 1)
                            PopupMenuItem(
                              value: index + 1,
                              child: Text(strings.readingRuleMoveDown),
                            ),
                        ],
                      ),
                    ),
              selected: widget.selectedCategoryId == category.id,
              entry: entry,
              rules: assigned,
              busy: busy,
              onEdit: (existing) => _editRule(category, existing),
              onDelete: () => _remove(category),
            );
            if (order == null) return tile;
            return Card.filled(
              key: ValueKey(category.id),
              margin: const EdgeInsets.only(bottom: Space.xs),
              child: tile,
            );
        }

        if (order == null) {
          return ListView.builder(
            shrinkWrap: true,
            padding: Space.sheet,
            itemCount: categories.length + 2,
            itemBuilder: (context, index) {
              if (index == 0) return header;
              if (index == categories.length + 1) return footer;
              return row(context, index - 1);
            },
          );
        }
        return PopScope(
          canPop: !busy,
          child: ReorderableListView.builder(
            shrinkWrap: true,
            padding: Space.sheet,
            header: header,
            footer: footer,
            buildDefaultDragHandles: false,
            itemCount: categories.length,
            itemBuilder: row,
            onReorderItem: (from, to) {
              if (!busy && _overview == source) _move(order, from, to);
            },
          ),
        );
      },
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({
    this.handle,
    required this.selected,
    required this.entry,
    required this.rules,
    required this.busy,
    required this.onEdit,
    required this.onDelete,
  });

  final Widget? handle;
  final bool selected;
  final CategoryEntry entry;
  final List<CategoryAutoRule> rules;
  final bool busy;
  final ValueChanged<CategoryAutoRule?> onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final primary = rules.isEmpty ? null : rules.last;
    final icon = Icon(
      Icons.auto_fix_high_rounded,
      color: primary != null ? colors.primary : null,
    );
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.xs),
      selected: selected,
      leading: handle ?? const Icon(Icons.folder_outlined),
      title: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.xs,
        children: [
          Text(
            entry.category.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          CountBadge(entry.memberCount),
        ],
      ),
      subtitle: primary == null
          ? null
          : Text(
              primary.summary(strings),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.primary),
            ),
      onTap: busy ? null : () => Navigator.pop(context, entry.category),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (rules.length < 2)
            IconButton(
              icon: icon,
              tooltip: strings.categoryRuleAuto,
              onPressed: busy ? null : () => onEdit(primary),
            )
          else
            PopupMenuButton<CategoryAutoRule>(
              enabled: !busy,
              icon: icon,
              tooltip: strings.categoryRuleAuto,
              onSelected: onEdit,
              itemBuilder: (_) => [
                for (final rule in rules)
                  PopupMenuItem(
                    value: rule,
                    child: Text(rule.summary(strings)),
                  ),
              ],
            ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: strings.categoryRuleDelete,
            onPressed: busy ? null : onDelete,
          ),
        ],
      ),
    );
  }
}

enum _Edit { saved, removed }

class _AutoRuleDialog extends StatefulWidget {
  const _AutoRuleDialog({
    required this.category,
    required this.existing,
    required this.store,
  });
  final Collection category;
  final CategoryAutoRule? existing;
  final CategoryRulesStore store;

  @override
  State<_AutoRuleDialog> createState() => _AutoRuleDialogState();
}

class _AutoRuleDialogState extends State<_AutoRuleDialog> {
  late CategoryRuleKind _kind =
      widget.existing?.kind ?? CategoryRuleKind.titleContains;
  late final _value = TextEditingController(text: widget.existing?.value ?? '');
  late bool _enabled = widget.existing?.enabled ?? true;
  bool _busy = false;
  _Message? _error;

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _commit(_Edit edit) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final current = widget.existing;
    try {
      if (edit == _Edit.removed && current != null) {
        await widget.store.deleteRule(current);
      } else {
        await widget.store.saveRule(
          CategoryAutoRule(
            categoryId: widget.category.id,
            id: current?.id ?? '',
            updatedAtMs: current?.updatedAtMs ?? 0,
            kind: _kind,
            value: _value.text,
            enabled: _enabled,
          ),
        );
      }
      if (mounted) Navigator.pop(context, edit);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is CategoryRuleFailure
            ? error.issue.message
            : (s) => edit == _Edit.removed
                  ? s.categoryRuleRemoveFailed
                  : s.categoryRuleSaveFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final label = switch (_kind) {
      CategoryRuleKind.titleContains => strings.categoryRuleTitleKeyword,
      CategoryRuleKind.authorContains => strings.categoryRuleAuthorKeyword,
      CategoryRuleKind.minChapters => strings.categoryRuleMinimum,
      _ => null,
    };
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(
          horizontal: Space.page,
          vertical: Space.lg,
        ),
        title: Text(strings.categoryRuleForCategory(widget.category.name)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: Space.xs,
              runSpacing: Space.xs,
              children: [
                for (final option in CategoryRuleKind.values)
                  ChoiceChip(
                    label: Text(option.label(strings)),
                    selected: _kind == option,
                    onSelected: _busy
                        ? null
                        : (_) => setState(() {
                            _kind = option;
                            _error = null;
                          }),
                  ),
              ],
            ),
            if (label != null) ...[
              const SizedBox(height: Space.md),
              TextField(
                controller: _value,
                enabled: !_busy,
                keyboardType: _kind == CategoryRuleKind.minChapters
                    ? TextInputType.number
                    : TextInputType.text,
                decoration: InputDecoration(labelText: label),
                onSubmitted: (_) => _commit(_Edit.saved),
              ),
            ],
            if (widget.existing != null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(strings.categoryRuleEnabled),
                value: _enabled,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _enabled = value),
              ),
            if (_error case final message?) ...[
              const SizedBox(height: Space.sm),
              Semantics(
                liveRegion: true,
                child: Text(
                  message(strings),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ],
        ),
        actions: [
          if (widget.existing != null)
            TextButton(
              onPressed: _busy ? null : () => _commit(_Edit.removed),
              child: Text(strings.categoryRuleRemove),
            ),
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _commit(_Edit.saved),
            child: Text(strings.categoryRuleSave),
          ),
        ],
      ),
    );
  }
}
