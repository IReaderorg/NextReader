import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:nextreader/design/motion.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart' show MetadataLabel, confirmReaderAction;
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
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

typedef _Message = String Function(AppStrings);

/// View data for one repository result. Filtering never changes the order
/// snapshot used by the engine's compare-and-set operation.
final class _Overview {
  _Overview(this.data, this.order, {required bool filing}) {
    if (filing) return;
    for (final rule in data.rules) {
      (rules[rule.categoryId] ??= []).add(rule);
      if (rule.enabled) active++;
    }
  }

  final CategoryOverview data;
  final CategoryOrder? order;
  final rules = <int, List<CategoryAutoRule>>{};
  int active = 0;
  final filed = <int, bool>{};

  late final _names = [
    for (final entry in data.categories) entry.category.name.toLowerCase(),
  ];
  String? _query;
  List<CategoryEntry>? _matches;

  List<CategoryEntry> matching(String query) {
    if (query.isEmpty) return data.categories;
    if (query == _query) return _matches!;
    _query = query;
    return _matches = [
      for (var i = 0; i < _names.length; i++)
        if (_names[i].contains(query)) data.categories[i],
    ];
  }
}

class _CollectionsSheetState extends State<CollectionsSheet> {
  final _name = TextEditingController();
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  Timer? _typing;
  String _query = '';
  bool _searching = false;
  late CategoryRulesStore _store;
  SecurityController? _security;
  Object _owner = Object();
  Future<_Overview>? _overview;
  bool _busy = false;
  _Message? _message;
  bool _failed = false;
  int? _failedFiling;
  ModalRoute<dynamic>? _dialog;

  bool _owns(Future<_Overview>? source) =>
      mounted &&
      source != null &&
      identical(source, _overview) &&
      _security?.sealed != true;

  bool _canAct(Future<_Overview>? source) =>
      _owns(source) && !_busy && ModalRoute.isCurrentOf(context) != false;

  void _watch(Future<_Overview> source, ModalRoute<dynamic> dialog) {
    if (_owns(source)) {
      _dialog = dialog;
    } else {
      scheduleMicrotask(() {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
  }

  void _dismissDialog() {
    final dialog = _dialog;
    _dialog = null;
    if (dialog == null) return;
    scheduleMicrotask(() {
      if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
    });
  }

  void _bind({bool replace = false}) {
    final store =
        widget.rulesStore ?? AppServicesScope.maybeOf(context)!.categoryRules;
    final security = SecurityScope.maybeOf(context);
    if (!replace &&
        _overview != null &&
        identical(store, _store) &&
        identical(security, _security) &&
        security?.sealed != true) {
      return;
    }
    _dismissDialog();
    _owner = Object();
    _store = store;
    _security = security;
    _busy = false;
    _message = null;
    _failedFiling = null;
    _typing?.cancel();
    _searching = false;
    _query = '';
    _name.clear();
    _search.clear();
    _overview = security?.sealed == true ? null : _load();
  }

  Future<_Overview> _load() async {
    final store = _store;
    final owner = _owner;
    final id = widget.bookId;
    final data = await store.overview(bookId: id);
    CategoryOrder? order;
    if (id == null && store is CategoryOrderStore && mounted && owner == _owner) {
      try {
        final expected = await (store as CategoryOrderStore).categoryOrder();
        // An intervening add can invalidate the displayed drag positions.
        final displayed = [for (final row in data.categories) row.category.id];
        if (listEquals(displayed, expected.ids)) order = expected;
      } catch (_) {
        // Keep category membership and rules usable on older hosts.
      }
    }
    return _Overview(data, order, filing: id != null);
  }

  Future<void> _saveOrder(
    Future<_Overview> source,
    CategoryOrder order,
    List<int> ids,
    bool showEmpty,
  ) async {
    final store = _store;
    if (_searching || store is! CategoryOrderStore) return;
    await _update(
      source,
      () async {
        await (store as CategoryOrderStore).reorderCategories(
          order,
          ids,
          showEmpty: showEmpty,
        );
      },
      failure: (s) => s.categoryOrderFailed,
      reloadOnError: true,
    );
  }

  void _move(Future<_Overview> source, CategoryOrder order, int from, int to) {
    final length = order.ids.length;
    if (_searching ||
        !_canAct(source) ||
        from == to ||
        from < 0 ||
        from >= length ||
        to < 0 ||
        to >= length) {
      return;
    }
    final next = List<int>.of(order.ids);
    next.insert(to, next.removeAt(from));
    _saveOrder(source, order, next, order.showEmpty);
  }

  void _refresh() {
    if (!_canAct(_overview)) return;
    setState(() {
      _overview = _load();
      _message = null;
    });
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _toggleSearch(bool show) {
    if (!_canAct(_overview)) return;
    _typing?.cancel();
    _top();
    setState(() {
      _searching = show;
      _search.clear();
      _query = '';
    });
  }

  void _filter(String value, int count) {
    _typing?.cancel();
    final query = value.trim().toLowerCase();
    void apply() {
      if (!mounted || !_searching || query == _query) return;
      _top();
      setState(() => _query = query);
    }

    if (count > 300 && query.isNotEmpty) {
      _typing = Timer(const Duration(milliseconds: 100), apply);
    } else {
      apply();
    }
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
        !identical(oldWidget.library, widget.library) ||
        !identical(oldWidget.rulesStore, widget.rulesStore)) {
      _bind(replace: true);
    }
  }

  @override
  void dispose() {
    _dismissDialog();
    _typing?.cancel();
    _name.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _update(
    Future<_Overview> source,
    Future<void> Function() action, {
    _Message? failure,
    bool reload = true,
    bool reloadOnError = false,
    int? filing,
  }) async {
    if (!_canAct(source)) return;
    setState(() {
      _busy = true;
      _failed = false;
      _failedFiling = null;
      _message = null;
    });
    try {
      await action();
    } catch (error) {
      if (!_owns(source)) return;
      _failed = true;
      _failedFiling = filing;
      if (filing == null) _top();
      _message = error is CategoryRuleFailure &&
              !(reloadOnError && error.issue == CategoryRuleIssue.conflict)
          ? error.issue.message
          : failure ?? (s) => s.categoryRuleChangeFailed;
    } finally {
      if (_owns(source)) {
        setState(() {
          _busy = false;
          if (_failed ? reloadOnError : reload) _overview = _load();
        });
      }
    }
  }

  Future<void> _create(Future<_Overview> source) async {
    final draft = _name.text;
    final text = draft.trim();
    if (text.isEmpty || _searching) return;
    await _update(source, () async {
      await widget.library.createCollection(text, bookId: widget.bookId);
      if (_owns(source) && _name.text == draft) _name.clear();
    });
  }

  Future<void> _remove(Future<_Overview> source, Collection category) async {
    if (!_canAct(source)) return;
    final strings = context.l10n;
    final confirm = await confirmReaderAction(
      context,
      strings.categoryRuleConfirmDelete(category.name),
      strings.categoryRuleKeepBooks,
      action: strings.delete,
      onRoute: (route) => _watch(source, route),
    );
    if (_owns(source)) _dialog = null;
    if (!confirm || !_canAct(source)) return;
    await _update(source, () async {
      await widget.library.deleteCollection(category.id);
      if (!_owns(source) || ModalRoute.isCurrentOf(context) == false) return;
      final selected = widget.selectedCategoryId;
      Navigator.pop(
        context,
        selected == null || selected == category.id ? Collection.all : null,
      );
    }, reload: false);
  }

  Future<void> _editRule(
    Future<_Overview> source,
    Collection category,
    CategoryAutoRule? existing,
  ) async {
    if (!_canAct(source)) return;
    final store = _store;
    final result = await showDialog<_Edit>(
      context: context,
      builder: (context) {
        _watch(source, ModalRoute.of(context)!);
        return _AutoRuleDialog(
          category: category,
          existing: existing,
          store: store,
          current: () => _owns(source),
        );
      },
    );
    if (!_owns(source)) return;
    _dialog = null;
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

  Future<void> _apply(Future<_Overview> source) => _update(source, () async {
    final report = await _store.applyRules();
    if (!_owns(source)) return;
    _message = (s) => report.assigned == 0
        ? s.categoryRuleNoChanges
        : s.categoryRuleApplied(report.assigned, report.rulesEvaluated);
  }, failure: (s) => s.categoryRuleApplyFailed);

  Widget _toolbar(AppStrings strings, int count) {
    final compact = MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 20;
    void finish() {
      if (_canAct(_overview)) Navigator.pop(context);
    }

    return Padding(
      padding: Space.gutter,
      child: Row(
        children: [
          if (_searching) ...[
            IconButton(
              tooltip: strings.closeSearch,
              onPressed: _busy ? null : () => _toggleSearch(false),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            Expanded(
              child: TextField(
                controller: _search,
                autofocus: true,
                maxLength: 80,
                textInputAction: TextInputAction.search,
                onChanged: (text) => _filter(text, count),
                decoration: InputDecoration(
                  hintText: strings.categorySearch,
                  counterText: '',
                  suffixIcon: IconButton(
                    tooltip: strings.clearSearch,
                    icon: const Icon(Icons.clear_rounded),
                    onPressed: () {
                      _search.clear();
                      _filter('', count);
                    },
                  ),
                ),
              ),
            ),
          ] else ...[
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  widget.bookId == null
                      ? strings.categories
                      : strings.categoryRuleOrganize,
                  style: Theme.of(context).textTheme.titleLarge,
                  maxLines: compact ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (count > 0)
              IconButton(
                icon: const Icon(Icons.search_rounded),
                tooltip: strings.categorySearch,
                onPressed: _busy ? null : () => _toggleSearch(true),
              ),
            if (compact)
              IconButton(
                tooltip: strings.done,
                onPressed: _busy ? null : finish,
                icon: const Icon(Icons.done_rounded),
              )
            else
              TextButton(
                onPressed: _busy ? null : finish,
                child: Text(strings.done),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = _overview;
    if (source == null) return const SizedBox.shrink();
    final id = widget.bookId;
    final strings = context.l10n;
    final theme = Theme.of(context);
    return FutureBuilder<_Overview>(
      key: ObjectKey(_owner),
      future: source,
      builder: (context, snapshot) {
        final view = snapshot.data;
        final data = view?.data;
        final order = _searching ? null : view?.order;
        final busy = _busy || snapshot.connectionState != ConnectionState.done;
        final categories = view?.matching(_query) ?? const <CategoryEntry>[];
        final active = view?.active ?? 0;
        final filter = _query;
        final searching = _searching;
        bool current() =>
            !busy &&
            _canAct(source) &&
            searching == _searching &&
            filter == _query &&
            _typing?.isActive != true;

        final header = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_searching) ...[
              TextField(
                controller: _name,
                maxLength: 80,
                onSubmitted: busy ? null : (_) => _create(source),
                decoration: InputDecoration(
                  hintText: strings.categoryRuleNewCategory,
                  counterText: '',
                  suffixIcon: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _name,
                    builder: (context, value, _) => IconButton(
                      tooltip: strings.categoryRuleCreate,
                      icon: const Icon(Icons.add_rounded),
                      onPressed: busy || value.text.trim().isEmpty
                          ? null
                          : () => _create(source),
                    ),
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
                  onChanged: busy
                      ? null
                      : (show) => _saveOrder(source, order, order.ids, show),
                )
              else if (!busy &&
                  id == null &&
                  data != null &&
                  _store is CategoryOrderStore)
                ListTile(
                  title: Text(strings.categoryOrderFailed),
                  trailing: TextButton(
                    onPressed: _refresh,
                    child: Text(strings.retry),
                  ),
                ),
              if (id == null)
                ListTile(
                  selected: widget.selectedCategoryId == Collection.all.id,
                  leading: const Icon(Icons.library_books_outlined),
                  title: Text(strings.categoryRuleAllBooks),
                  onTap: _busy
                      ? null
                      : () {
                          if (_canAct(source)) Navigator.pop(context, Collection.all);
                        },
                ),
            ] else if ((view?.order?.ids.length ?? 0) > 1)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.sm),
                child: Text(
                  strings.categoryOrderFiltered,
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (snapshot.hasError) ...[
              Text(strings.categoryRuleLoadFailed),
              TextButton(onPressed: _refresh, child: Text(strings.tryAgain)),
            ] else if (!busy && _searching && categories.isEmpty) ...[
              ListTile(title: Text(strings.noResultsFound)),
              if (_name.text.trim().isEmpty && filter.isNotEmpty)
                TextButton.icon(
                  onPressed: () {
                    if (!current() || _name.text.trim().isNotEmpty) return;
                    _name.text = _search.text.trim();
                    _toggleSearch(false);
                    _create(source);
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: Text(strings.categoryRuleCreate),
                ),
            ],
            if (id == null && active > 0 && !_searching)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.sm),
                child: FilledButton.tonalIcon(
                  onPressed: busy ? null : () => _apply(source),
                  icon: const Icon(Icons.auto_fix_high_rounded),
                  label: Text(strings.categoryRuleApply(active)),
                ),
              ),
            if (_failedFiling == null && _message != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _message!(strings),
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
            if (id == null && data != null && !_searching) ...[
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
                      onPressed: busy
                          ? null
                          : () {
                              if (!current()) return;
                              Navigator.pop(
                                context,
                                Collection(smart.id, smart.label(strings)),
                              );
                            },
                    ),
                ],
              ),
            ],
          ],
        );

        Widget row(BuildContext context, int index) {
          final entry = categories[index];
          final category = entry.category;
          if (id != null) {
            final filing = view!;
            return CheckboxListTile(
              key: ValueKey(category.id),
              title: MetadataLabel(category.name, maxLines: 3),
              subtitle: _failedFiling == category.id && _message != null
                  ? Semantics(
                      liveRegion: true,
                      child: Text(
                        _message!(strings),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    )
                  : null,
              value: filing.filed[category.id] ?? entry.checked,
              onChanged: busy
                  ? null
                  : (value) {
                      if (value == null || !current()) return;
                      _update(
                        source,
                        () async {
                          await widget.library.assign(category.id, id, value);
                          if (_owns(source)) filing.filed[category.id] = value;
                        },
                        failure: (s) => s.categoryRuleSelectionFailed,
                        filing: category.id,
                        // The filing view only displays membership. Keep the
                        // confirmed flag until the next authoritative overview.
                        reload: false,
                      );
                    },
            );
          }
          final assigned = view!.rules[category.id] ?? const <CategoryAutoRule>[];
          final tile = _CategoryTile(
            handle: order == null || order.ids.length < 2
                ? null
                : ReorderableDragStartListener(
                    index: index,
                    enabled: !busy,
                    child: PopupMenuButton<int>(
                      enabled: !busy,
                      icon: const Icon(Icons.drag_handle_rounded),
                      tooltip: [category.name, strings.categoryOrderMove].join('\n'),
                      onSelected: (to) {
                        if (!current() || order.ids[index] != category.id) return;
                        _move(source, order, index, to);
                      },
                      itemBuilder: (_) => [
                        if (index > 1)
                          PopupMenuItem(
                            value: 0,
                            child: Text(strings.categoryOrderFirst),
                          ),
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
                        if (index < order.ids.length - 2)
                          PopupMenuItem(
                            value: order.ids.length - 1,
                            child: Text(strings.categoryOrderLast),
                          ),
                      ],
                    ),
                  ),
            selected: widget.selectedCategoryId == category.id,
            entry: entry,
            rules: assigned,
            busy: busy,
            onPick: () {
              if (current()) Navigator.pop(context, category);
            },
            onEdit: (existing) {
              if (current()) _editRule(source, category, existing);
            },
            onDelete: () {
              if (current()) _remove(source, category);
            },
          );
          if (order == null) {
            return KeyedSubtree(key: ValueKey(category.id), child: tile);
          }
          return Card.filled(
            key: ValueKey(category.id),
            margin: const EdgeInsets.only(bottom: Space.xs),
            child: tile,
          );
        }

        final list = order == null
            ? ListView.builder(
                controller: _scroll,
                shrinkWrap: true,
                padding: Space.sheet,
                itemCount: categories.length + 2,
                itemBuilder: (context, index) {
                  if (index == 0) return header;
                  if (index == categories.length + 1) return footer;
                  return row(context, index - 1);
                },
              )
            : ReorderableListView.builder(
                scrollController: _scroll,
                shrinkWrap: true,
                padding: Space.sheet,
                header: header,
                footer: footer,
                buildDefaultDragHandles: false,
                itemCount: categories.length,
                itemBuilder: row,
                onReorderItem: (from, to) {
                  if (current()) _move(source, order, from, to);
                },
              );
        return PopScope(
          canPop: !_busy && !_searching,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && _searching && !_busy) _toggleSearch(false);
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _toolbar(strings, data?.categories.length ?? 0),
              if (busy) const LoadingBar(),
              Flexible(child: list),
            ],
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
    required this.onPick,
    required this.onEdit,
    required this.onDelete,
  });

  final Widget? handle;
  final bool selected;
  final CategoryEntry entry;
  final List<CategoryAutoRule> rules;
  final bool busy;
  final VoidCallback onPick;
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
    final actions = [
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
    ];
    final summary = primary == null
        ? null
        : Text(
            primary.summary(strings),
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colors.primary),
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked = constraints.maxWidth < 320 ||
            MediaQuery.textScalerOf(context).scale(14) > 20;
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.xs),
          selected: selected,
          leading: handle ?? const Icon(Icons.folder_outlined),
          title: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.xs,
            children: [
              MetadataLabel(entry.category.name, maxLines: 2),
              CountBadge(entry.memberCount),
            ],
          ),
          subtitle: stacked
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (summary != null) summary,
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(alignment: WrapAlignment.end, children: actions),
                    ),
                  ],
                )
              : summary,
          onTap: busy ? null : onPick,
          trailing: stacked
              ? null
              : Row(mainAxisSize: MainAxisSize.min, children: actions),
        );
      },
    );
  }
}

enum _Edit { saved, removed }

class _AutoRuleDialog extends StatefulWidget {
  const _AutoRuleDialog({
    required this.category,
    required this.existing,
    required this.store,
    required this.current,
  });
  final Collection category;
  final CategoryAutoRule? existing;
  final CategoryRulesStore store;
  final bool Function() current;

  @override
  State<_AutoRuleDialog> createState() => _AutoRuleDialogState();
}

class _AutoRuleDialogState extends State<_AutoRuleDialog> {
  late CategoryRuleKind _kind =
      widget.existing?.kind ?? CategoryRuleKind.titleContains;
  late final _value = TextEditingController(text: widget.existing?.value ?? '');
  final _drafts = <CategoryRuleKind, TextEditingValue>{};
  late bool _enabled = widget.existing?.enabled ?? true;
  bool _busy = false;
  _Message? _error;
  bool _invalidInput = false;

  void _select(CategoryRuleKind kind) {
    if (_busy || kind == _kind) return;
    setState(() {
      _drafts[_kind] = _value.value;
      _kind = kind;
      _value.value = _drafts[kind] ?? TextEditingValue.empty;
      _error = null;
      _invalidInput = false;
    });
  }

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
  }

  Future<void> _commit(_Edit edit) async {
    if (_busy || !widget.current() || ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _invalidInput = false;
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
      if (!mounted || !widget.current()) return;
      final route = ModalRoute.of(context);
      if (route?.isCurrent == true) {
        Navigator.pop(context, edit);
      } else if (route != null && route.isActive) {
        route.navigator?.removeRoute(route, edit);
      }
    } catch (error) {
      if (!mounted || !widget.current()) return;
      setState(() {
        _busy = false;
        _invalidInput = error is CategoryRuleFailure &&
            (error.issue == CategoryRuleIssue.keyword ||
                error.issue == CategoryRuleIssue.threshold ||
                error.issue == CategoryRuleIssue.value);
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
                    onSelected: _busy ? null : (_) => _select(option),
                  ),
              ],
            ),
            if (label != null) ...[
              const SizedBox(height: Space.md),
              TextField(
                controller: _value,
                readOnly: _busy,
                keyboardType: _kind == CategoryRuleKind.minChapters
                    ? TextInputType.number
                    : TextInputType.text,
                decoration: InputDecoration(
                  labelText: label,
                  errorText: _invalidInput ? _error?.call(strings) : null,
                  errorMaxLines: 4,
                ),
                onChanged: _invalidInput
                    ? (_) => setState(() {
                        _invalidInput = false;
                        _error = null;
                      })
                    : null,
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
            if ((!_invalidInput || label == null) && _error != null) ...[
              const SizedBox(height: Space.sm),
              Semantics(
                liveRegion: true,
                child: Text(
                  _error!(strings),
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
            onPressed: _busy
                ? null
                : () {
                    if (ModalRoute.isCurrentOf(context) == true) {
                      Navigator.pop(context);
                    }
                  },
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
