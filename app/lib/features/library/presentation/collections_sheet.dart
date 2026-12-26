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
import '../domain/shelf/shelf_mutations.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_view.dart';
import 'category_labels.dart';

part 'category_rule_dialog.dart';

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
  _Overview(this.data, this.order, {required bool filing, this.revision}) {
    if (filing) return;
    for (final rule in data.rules) {
      (rules[rule.categoryId] ??= []).add(rule);
      if (rule.enabled) active++;
    }
  }

  final CategoryOverview data;
  final CategoryOrder? order;
  final String? revision;
  late final byId = {for (final row in data.categories) row.category.id: row};
  final rules = <int, List<CategoryAutoRule>>{};
  int active = 0;
  final filed = <int, bool>{};

  late final _names = [
    for (final entry in data.categories) entry.category.name.toLowerCase(),
  ];
  String? _query;
  AppStrings? _language;
  List<CategoryEntry>? _matches;

  List<CategoryEntry> matching(String query, AppStrings strings) {
    if (query.isEmpty) return data.categories;
    if (query == _query && identical(_language, strings)) return _matches!;
    _query = query;
    _language = strings;
    return _matches = [
      for (var i = 0; i < _names.length; i++)
        if (_names[i].contains(query) ||
            rules[data.categories[i].category.id]?.any(
                  (rule) => rule.summary(strings).toLowerCase().contains(query),
                ) ==
                true)
          data.categories[i],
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
  bool _reviewing = false;
  ({bool searching, double offset})? _beforeReview;
  final _pending = <int, ({Collection category, bool value})>{};
  late CategoryRulesStore _store;
  SecurityController? _security;
  int? _session;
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
      _session == _security?.coverSession &&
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
        _session == security?.coverSession &&
        security?.sealed != true) {
      return;
    }
    _dismissDialog();
    _owner = Object();
    _store = store;
    _security = security;
    _session = security?.coverSession;
    _busy = false;
    _message = null;
    _failedFiling = null;
    _typing?.cancel();
    _searching = false;
    _pending.clear();
    _reviewing = false;
    _beforeReview = null;
    _query = '';
    _name.clear();
    _search.clear();
    _overview = security?.sealed == true ? null : _load();
  }

  Future<_Overview> _load() async {
    final store = _store;
    final owner = _owner;
    final id = widget.bookId;
    if (id != null && widget.library is ShelfMutations) {
      final review = await widget.library.reviewShelfFiling([id]);
      return _Overview(
        (
          categories: [
            for (final entry in review.memberships.entries)
              (
                category: entry.key,
                memberCount: entry.value,
                checked: entry.value > 0,
              ),
          ],
          rules: const [],
          smartCounts: const {},
        ),
        null,
        filing: true,
        revision: review.revision,
      );
    }
    final data = await store.overview(bookId: id);
    CategoryOrder? order;
    if (id == null &&
        store is CategoryOrderStore &&
        mounted &&
        owner == _owner) {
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

  void _reviewChanges(bool show) {
    final source = _overview;
    if (!_canAct(source) || show == _reviewing) return;
    _typing?.cancel();
    FocusScope.of(context).unfocus();
    final previous = _beforeReview;
    final query = _search.text.trim().toLowerCase();
    if (show) {
      // A pending debounce belongs to the new query, not the scrolled results.
      _beforeReview = (
        searching: _searching,
        offset: query == _query && _scroll.hasClients ? _scroll.offset : 0.0,
      );
    } else {
      _beforeReview = null;
    }
    _top();
    setState(() {
      _searching = !show && previous?.searching == true;
      _query = query;
      _reviewing = show;
    });
    if (show || previous == null || previous.offset <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_canAct(source) ||
          _reviewing ||
          _searching != previous.searching ||
          _query != query ||
          _typing?.isActive == true ||
          !_scroll.hasClients ||
          _scroll.position.isScrollingNotifier.value) {
        return;
      }
      _scroll.jumpTo(
        previous.offset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
      );
    });
  }

  Future<void> _discardChanges(Future<_Overview> source) async {
    if (!_canAct(source)) return;
    final s = context.l10n;
    final discard = await confirmReaderAction(
      context,
      s.providerDiscard,
      s.bookFlowDiscardCategories,
      action: s.bookFlowDiscardDraft,
      onRoute: (route) => _watch(source, route),
    );
    if (_owns(source)) _dialog = null;
    if (mounted && discard && _canAct(source)) Navigator.pop(context);
  }

  Future<void> _file(Future<_Overview> source, _Overview view) async {
    final id = widget.bookId;
    final revision = view.revision;
    final repo = widget.library;
    if (!_reviewing ||
        _searching ||
        _pending.isEmpty ||
        !_canAct(source) ||
        id == null ||
        revision == null ||
        repo is! ShelfMutations) {
      return;
    }
    final added = <int>[], removed = <int>[];
    for (final change in _pending.values) {
      final row = view.byId[change.category.id];
      if (row == null || row.category.name != change.category.name) return;
      if (row.checked != change.value) {
        (change.value ? added : removed).add(change.category.id);
      }
    }
    await _update(
      source,
      () async {
        if (added.isNotEmpty || removed.isNotEmpty) {
          await (repo as ShelfMutations).changeShelfCategories(
            [id],
            added,
            removed,
            revision: revision,
          );
        }
        if (!mounted || !_owns(source)) return;
        _pending.clear();
        _reviewing = false;
        final route = ModalRoute.of(context);
        if (route?.isCurrent == true) {
          Navigator.pop(context);
        } else if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      },
      failure: (s) => s.categoryRuleSelectionFailed,
      reload: false,
      reloadOnError: true,
    );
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
      _message = error is StaleShelf
          ? (s) => s.bookFlowFilingChanged
          : error is CategoryRuleFailure &&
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
      if (!mounted ||
          !_owns(source) ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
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
      barrierDismissible: false,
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

  Future<void> _apply(Future<_Overview> source, _Overview view) async {
    if (!_canAct(source) || _searching || view.active == 0) return;
    final store = _store;
    final guarded = store is ReviewedCategoryRules ? store : null;
    bool current() =>
        _owns(source) &&
        !_searching &&
        identical(store, _store) &&
        ModalRoute.isCurrentOf(context) == true;
    await _update(
      source,
      () async {
        final plan = await guarded?.reviewApplication();
        if (!current()) return;
        final rules =
            plan?.rules ??
            view.data.rules.where((rule) => rule.enabled).toList();
        final targets = plan == null
            ? view.byId
            : {for (final entry in plan.categories) entry.category.id: entry};
        if (rules.any((rule) => !targets.containsKey(rule.categoryId))) {
          _failed = true;
          _message = (s) => s.bookFlowRulesChanged;
          return;
        }
        if (rules.isEmpty || plan?.assigned == 0) {
          _message = (s) => s.categoryRuleNoChanges;
          _top();
          return;
        }
        if (!mounted) return;
        final approved = await showDialog<bool>(
          context: context,
          builder: (context) {
            _watch(source, ModalRoute.of(context)!);
            final s = context.l10n;
            return AlertDialog(
              title: Text(s.categoryRuleApply(rules.length)),
              content: SizedBox(
                width: Space.rail,
                height: MediaQuery.sizeOf(context).height * .45,
                child: ListView.builder(
                  itemCount: rules.length + 1,
                  itemBuilder: (_, index) {
                    if (index == 0) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (plan != null) ...[
                            Text(
                              s.categoryRuleNewAssignments(plan.assigned),
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: Space.sm),
                          ],
                          Text(s.bookFlowRulesScope),
                        ],
                      );
                    }
                    final rule = rules[index - 1];
                    final row = targets[rule.categoryId]!;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        s.categoryRuleSmartCount(
                          row.category.name,
                          row.memberCount,
                        ),
                      ),
                      subtitle: Text(rule.summary(s)),
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(s.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(s.apply),
                ),
              ],
            );
          },
        );
        if (_owns(source)) _dialog = null;
        if (approved != true || !current()) return;
        final RuleApplication report;
        if (plan != null) {
          try {
            report = await guarded!.applyReviewed(plan.previewId);
          } on CategoryRuleFailure catch (failure) {
            if (failure.issue != CategoryRuleIssue.conflict) rethrow;
            if (!_owns(source)) return;
            _failed = true;
            _message = (s) => s.categoryRulePlanChanged;
            _top();
            return;
          }
        } else {
          // Older stores cannot bind the write to a review. Re-read the
          // enabled set before applying, as on previous app versions.
          final latest = await store.overview();
          if (!current()) return;
          final names = {
            for (final row in latest.categories)
              row.category.id: row.category.name,
          };
          final enabled = {
            for (final rule in latest.rules)
              if (rule.enabled) rule.id: rule,
          };
          if (enabled.length != rules.length ||
              rules.any((rule) {
                final saved = enabled[rule.id];
                return saved == null ||
                    saved.updatedAtMs != rule.updatedAtMs ||
                    saved.categoryId != rule.categoryId ||
                    saved.kind != rule.kind ||
                    saved.value != rule.value ||
                    names[rule.categoryId] !=
                        targets[rule.categoryId]?.category.name;
              })) {
            _failed = true;
            _message = (s) => s.bookFlowRulesChanged;
            return;
          }
          report = await store.applyRules();
        }
        if (!_owns(source)) return;
        _message = (s) => report.assigned == 0
            ? s.categoryRuleNoChanges
            : s.categoryRuleApplied(report.assigned, report.rulesEvaluated);
        _top();
      },
      failure: (s) => s.categoryRuleApplyFailed,
      reloadOnError: true,
    );
  }

  Widget _toolbar(AppStrings strings, int count, {VoidCallback? apply}) {
    final compact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 20;
    void finish() {
      if (_pending.isNotEmpty) {
        _reviewChanges(true);
      } else if (_canAct(_overview)) {
        Navigator.pop(context);
      }
    }

    final pending = strings.bookFlowPendingCategories(_pending.length);
    final action = _reviewing
        ? strings.apply
        : _pending.isEmpty
        ? strings.done
        : pending;
    final submit = _busy
        ? null
        : _reviewing
        ? apply
        : finish;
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
                  hintText: widget.bookId == null
                      ? strings.bookFlowSearchRules
                      : strings.categorySearch,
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
            if (_pending.isNotEmpty)
              IconButton(
                tooltip: pending,
                onPressed: submit,
                icon: Badge(
                  label: Text(strings.formatNumber(_pending.length)),
                  child: const Icon(Icons.fact_check_outlined),
                ),
              ),
          ] else ...[
            if (_reviewing)
              IconButton(
                tooltip: strings.back,
                onPressed: _busy ? null : () => _reviewChanges(false),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  _reviewing || _pending.isNotEmpty
                      ? pending
                      : widget.bookId == null
                      ? strings.categories
                      : strings.categoryRuleOrganize,
                  style: Theme.of(context).textTheme.titleLarge,
                  maxLines: compact ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (count > 0 && !_reviewing)
              IconButton(
                icon: const Icon(Icons.search_rounded),
                tooltip: widget.bookId == null
                    ? strings.bookFlowSearchRules
                    : strings.categorySearch,
                onPressed: _busy ? null : () => _toggleSearch(true),
              ),
            if (compact || (!_reviewing && _pending.isNotEmpty))
              IconButton(
                tooltip: action,
                onPressed: submit,
                icon: Icon(
                  _pending.isNotEmpty && !_reviewing
                      ? Icons.fact_check_outlined
                      : Icons.done_rounded,
                ),
              )
            else
              TextButton(onPressed: submit, child: Text(action)),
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
        final categories = _reviewing
            ? const <CategoryEntry>[]
            : view?.matching(_query, strings) ?? const <CategoryEntry>[];
        final pending = _reviewing
            ? _pending.values.toList(growable: false)
            : null;
        final missing =
            pending != null &&
            pending.any(
              (change) =>
                  view?.byId[change.category.id]?.category.name !=
                  change.category.name,
            );
        final smartMatches = [
          if (id == null && data != null)
            for (final smart in SmartCategory.values)
              if (_query.isEmpty ||
                  smart.label(strings).toLowerCase().contains(_query))
                smart,
        ];
        final active = view?.active ?? 0;
        final filter = _query;
        final searching = _searching;
        final reviewing = _reviewing;
        bool current() =>
            !busy &&
            _canAct(source) &&
            searching == _searching &&
            reviewing == _reviewing &&
            filter == _query &&
            _typing?.isActive != true;

        final header = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_searching && !_reviewing) ...[
              TextField(
                controller: _name,
                maxLength: 80,
                onSubmitted: busy ? null : (_) => _create(source),
                decoration: InputDecoration(
                  hintText: strings.categoryRuleNewCategory,
                  helperText: view?.revision != null
                      ? strings.bookFlowCreateAndFile
                      : null,
                  helperMaxLines: 3,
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
                          if (_canAct(source)) {
                            Navigator.pop(context, Collection.all);
                          }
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
            ] else if (!busy &&
                _searching &&
                categories.isEmpty &&
                smartMatches.isEmpty) ...[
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
                  onPressed: busy ? null : () => _apply(source, view!),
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
        final heading = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            if (smartMatches.isNotEmpty && data != null)
              ExpansionTile(
                key: ValueKey(searching),
                tilePadding: EdgeInsets.zero,
                initiallyExpanded:
                    searching ||
                    smartMatches.any(
                      (smart) => smart.id == widget.selectedCategoryId,
                    ),
                title: Text(strings.categoryRuleSmart),
                children: [
                  Wrap(
                    spacing: Space.sm,
                    runSpacing: Space.xs,
                    children: [
                      for (final smart in smartMatches)
                        ActionChip(
                          avatar: widget.selectedCategoryId == smart.id
                              ? const Icon(Icons.check_rounded)
                              : null,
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
              ),
          ],
        );

        Widget row(BuildContext context, int index) {
          final entry = categories[index];
          final category = entry.category;
          if (id != null) {
            final filing = view!;
            final draft = _pending[category.id];
            // A refresh may have reassigned an ID to a different name. Keep
            // the old choice in review until explicitly undone.
            final conflict =
                draft != null && draft.category.name != category.name;
            return CheckboxListTile(
              key: ValueKey(category.id),
              title: MetadataLabel(category.name, maxLines: 3),
              subtitle: conflict
                  ? Text(strings.bookFlowCategoryUnavailable)
                  : _failedFiling == category.id && _message != null
                  ? Semantics(
                      liveRegion: true,
                      child: Text(
                        _message!(strings),
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    )
                  : null,
              value: conflict
                  ? entry.checked
                  : draft?.value ?? filing.filed[category.id] ?? entry.checked,
              onChanged: busy || conflict
                  ? null
                  : (value) {
                      if (value == null || !current()) return;
                      if (filing.revision != null) {
                        setState(() {
                          if (value == entry.checked) {
                            _pending.remove(category.id);
                          } else {
                            _pending[category.id] = (
                              category: category,
                              value: value,
                            );
                          }
                        });
                        return;
                      }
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
          final assigned =
              view!.rules[category.id] ?? const <CategoryAutoRule>[];
          final tile = _CategoryTile(
            handle: order == null || order.ids.length < 2
                ? null
                : ReorderableDragStartListener(
                    index: index,
                    enabled: !busy,
                    child: PopupMenuButton<int>(
                      enabled: !busy,
                      icon: const Icon(Icons.drag_handle_rounded),
                      tooltip: [
                        category.name,
                        strings.categoryOrderMove,
                      ].join('\n'),
                      onSelected: (to) {
                        if (!current() || order.ids[index] != category.id) {
                          return;
                        }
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

        final list = pending != null
            ? ListView.builder(
                controller: _scroll,
                shrinkWrap: true,
                padding: Space.sheet,
                itemCount: pending.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) return header;
                  final change = pending[index - 1];
                  final category = change.category;
                  final actual = view?.byId[category.id];
                  return ListTile(
                    key: ValueKey(category.id),
                    title: MetadataLabel(category.name, maxLines: 3),
                    subtitle: Text(
                      actual == null || actual.category.name != category.name
                          ? strings.bookFlowCategoryUnavailable
                          : actual.checked == change.value
                          ? strings.bookFlowFilingAlreadySaved
                          : change.value
                          ? strings.add
                          : strings.remove,
                    ),
                    trailing: IconButton(
                      tooltip: strings.undo,
                      icon: const Icon(Icons.undo_rounded),
                      onPressed: busy || view == null
                          ? null
                          : () {
                              if (!current()) return;
                              setState(() => _pending.remove(category.id));
                              if (_pending.isEmpty) _reviewChanges(false);
                            },
                    ),
                  );
                },
              )
            : order == null
            ? ListView.builder(
                controller: _scroll,
                shrinkWrap: true,
                padding: Space.sheet,
                itemCount: categories.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) return heading;
                  return row(context, index - 1);
                },
              )
            : ReorderableListView.builder(
                scrollController: _scroll,
                shrinkWrap: true,
                padding: Space.sheet,
                header: heading,
                buildDefaultDragHandles: false,
                itemCount: categories.length,
                itemBuilder: row,
                onReorderItem: (from, to) {
                  if (current()) _move(source, order, from, to);
                },
              );
        return PopScope(
          canPop: !_busy && !_searching && _pending.isEmpty,
          onPopInvokedWithResult: (popped, _) {
            if (popped || _busy) return;
            if (_searching) {
              _toggleSearch(false);
            } else if (_reviewing) {
              _reviewChanges(false);
            } else if (_pending.isNotEmpty) {
              _discardChanges(source);
            }
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _toolbar(
                strings,
                data?.categories.length ?? 0,
                apply: !busy && !missing && view?.revision != null
                    ? () => _file(source, view!)
                    : null,
              ),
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
              PopupMenuItem(value: rule, child: Text(rule.summary(strings))),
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
            rules.map((rule) => rule.summary(strings)).join('\n'),
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colors.primary),
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 320 ||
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
                    ?summary,
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        children: actions,
                      ),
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
