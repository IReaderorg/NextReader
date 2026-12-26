import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/category_rules.dart';
import '../domain/library.dart';

String _label(AppStrings strings, Collection category) => switch (category.id) {
  -1 => strings.filingAsk,
  0 => strings.filingNone,
  _ => category.name,
};

/// Only a fresh addition made under Always ask can have a pending choice.
/// Filing is independent of the import outcome.
Future<void> askBookCategory(BuildContext context, Book book) =>
    askImportedCategories(context, [book]);

/// One confirmed import batch, never an arbitrary set of existing books.
/// A duplicate file may return the same book that was just added.
Future<void> askImportedCategories(
  BuildContext context,
  List<Book> imported,
) async {
  if (!context.mounted || imported.isEmpty || imported.length > 50) return;
  final Object? store = AppServicesScope.maybeOf(context)?.categoryRules;
  if (store is! DefaultCategoryStore) return;
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final route = ModalRoute.of(context);
  bool current() =>
      context.mounted &&
      route?.isActive != false &&
      identical(
        context
            .getInheritedWidgetOfExactType<AppServicesScope>()
            ?.services
            .categoryRules,
        store,
      ) &&
      identical(
        context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        security,
      ) &&
      security?.sealed != true &&
      session == security?.coverSession;
  bool inFront() => current() && route?.isCurrent != false;
  if (!inFront()) return;
  final distinct = <int, Book>{};
  for (final book in imported) {
    distinct.putIfAbsent(book.id, () => book);
  }
  final pending = <Book>[];
  var failed = false;
  try {
    final batch = store is BatchCategoryStore
        ? store as BatchCategoryStore
        : null;
    final prompts = await batch?.pendingBatch(
      distinct.keys.toList(growable: false),
    );
    if (!context.mounted || !inFront()) return;
    if (prompts != null) {
      for (final book in distinct.values) {
        if (prompts.contains(book.id)) pending.add(book);
      }
    } else {
      // Older hosts can report only one prompt at a time.
      if (distinct.length > 1 && (await store.current()).id != -1) return;
      for (final book in distinct.values) {
        if (!inFront()) return;
        try {
          if (await store.pending(book.id)) pending.add(book);
        } catch (_) {
          failed = true;
        }
      }
    }
    if (!context.mounted || !inFront()) return;
    if (pending.isNotEmpty) {
      final result = await sheet<Collection>(
        context,
        _Picker(
          store: store,
          title: pending.length == 1 ? pending.single.title : null,
          count: pending.length,
          current: current,
        ),
      );
      if (!inFront()) return;
      // Dismissing a prompt and choosing No category leave books unfiled.
      // Keep the reviewed name with the id until the engine accepts both.
      final chosen = result == null || result.id == 0 ? null : result;
      if (batch != null && prompts != null) {
        await batch.finishBatch([for (final book in pending) book.id], chosen);
      } else {
        for (final book in pending) {
          if (!inFront()) return;
          try {
            await store.finish(book.id, chosen?.id);
          } catch (_) {
            failed = true;
          }
        }
      }
    }
  } on CategoryRuleFailure catch (failure) {
    if (failure.issue == CategoryRuleIssue.conflict &&
        context.mounted &&
        inFront()) {
      notify(context, context.l10n.filingConflict);
      return;
    }
    failed = true;
  } catch (_) {
    failed = true;
  }
  if (failed && context.mounted && inFront()) {
    final s = context.l10n;
    notify(context, distinct.length == 1 ? s.filingSaved : s.filingBatchSaved);
  }
}

class DefaultCategoryTile extends StatefulWidget {
  const DefaultCategoryTile({super.key});
  @override
  State<DefaultCategoryTile> createState() => _DefaultCategoryTileState();
}

class _DefaultCategoryTileState extends State<DefaultCategoryTile> {
  DefaultCategoryStore? _store;
  Collection? _current;
  bool _busy = false;
  bool _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Object? owner = AppServicesScope.maybeOf(context)?.categoryRules;
    final store = owner is DefaultCategoryStore ? owner : null;
    if (identical(store, _store)) return;
    _store = store;
    _current = null;
    _failed = false;
    _busy = false;
    if (store != null) unawaited(_load());
  }

  Future<void> _load() async {
    final store = _store;
    if (store == null) return;
    try {
      final result = await store.current();
      if (mounted && identical(store, _store)) {
        setState(() {
          _current = result;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted && identical(store, _store)) setState(() => _failed = true);
    }
  }

  Future<void> _edit() async {
    final store = _store;
    if (_busy || store == null) return;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    bool valid() =>
        mounted &&
        identical(store, _store) &&
        route?.isActive != false &&
        identical(
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
          security,
        ) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!valid() || route?.isCurrent == false) return;
    setState(() => _busy = true);
    try {
      final current = await store.current();
      if (!mounted || !valid() || route?.isCurrent == false) return;
      final selected = await sheet<Collection>(
        context,
        _Picker(store: store, selected: current.id, current: valid),
      );
      if (!mounted || !valid() || route?.isCurrent == false) return;
      final result = selected == null || selected.id == current.id
          ? current
          : await store.choose(current.id, selected.id);
      if (mounted && valid()) {
        setState(() => _current = result);
      }
    } catch (_) {
      if (mounted && valid() && route?.isCurrent != false) {
        notify(context, context.l10n.filingChanged);
        await _load();
      }
    } finally {
      if (mounted && identical(store, _store)) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_store == null) return const SizedBox.shrink();
    final s = context.l10n;
    return ListTile(
      leading: const Icon(Icons.folder_open_outlined),
      title: Text(s.filingDefaultChoice),
      subtitle: _failed
          ? Text(s.retry)
          : _current == null
          ? null
          : MetadataLabel(_label(s, _current!)),
      trailing: const Icon(Icons.arrow_drop_down),
      onTap: _busy
          ? null
          : _failed
          ? _load
          : _edit,
    );
  }
}

class _Picker extends StatefulWidget {
  const _Picker({
    required this.store,
    this.title,
    this.selected,
    this.count = 0,
    this.current,
  });
  final DefaultCategoryStore store;
  final String? title;
  final int? selected;
  final int count;
  final bool Function()? current;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _items = <Collection>[];
  final _query = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  String _term = '';
  bool _filterAvailable = false;
  static const _page = 50;
  var _busy = false, _more = true, _failed = false;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter(String value) {
    final next = value.trim().toLowerCase();
    if (next == _term) return;
    setState(() => _term = next);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _load() async {
    if (_busy || !_more || widget.current?.call() == false) return;
    setState(() {
      _busy = true;
      _failed = false;
      if (_changed) {
        _items.clear();
        _changed = false;
      }
    });
    try {
      // Re-read the boundary row so a shifted offset cannot silently skip
      // or repeat a destination while the chooser is open.
      final overlap = _items.isEmpty ? 0 : 1;
      final page = await widget.store.page(_items.length - overlap, _page);
      if (!mounted || widget.current?.call() == false) return;
      final ids = {for (final item in _items) item.id};
      if ((overlap != 0 &&
              (page.isEmpty ||
                  page.first.id != _items.last.id ||
                  page.first.name != _items.last.name)) ||
          page.skip(overlap).any((item) => item.id <= 0 || !ids.add(item.id))) {
        _changed = true;
        return;
      }
      _items.addAll(page.skip(overlap));
      _more = page.length == _page;
      _filterAvailable = _filterAvailable || _items.length > 10 || _more;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.current != null) {
      // An open sheet may outlive its originating route or unlocked session.
      SecurityScope.maybeOf(context);
      AppServicesScope.maybeOf(context);
      if (!widget.current!()) {
        final route = ModalRoute.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
        });
        return const SizedBox.shrink();
      }
    }
    final s = context.l10n;
    final heading = widget.count > 1
        ? s.filingBatchChoose(s.formatNumber(widget.count))
        : widget.title == null
        ? s.filingDefaultChoice
        : s.filingChoose(widget.title!);
    final system = [
      if (widget.count == 0) const Collection(-1, ''),
      const Collection(0, ''),
    ];
    final matches = _term.isEmpty
        ? _items
        : _items
              .where((item) => item.name.toLowerCase().contains(_term))
              .toList(growable: false);
    final optionCount = system.length + matches.length;
    final list = ListView.builder(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      shrinkWrap: true,
      padding: Space.sheet,
      itemCount: optionCount + 1 + (_more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    heading,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (_term.isNotEmpty && !_changed)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      s.bookFlowCategoryMatches(matches.length, _items.length),
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
              ],
            ),
          );
        }
        if (index > optionCount) {
          if (_changed) {
            return Column(
              children: [
                Semantics(liveRegion: true, child: Text(s.filingChanged)),
                TextButton(onPressed: _load, child: Text(s.retry)),
              ],
            );
          }
          return _busy
              ? const LoadingBar()
              : TextButton(
                  onPressed: _load,
                  child: Text(_failed ? s.retry : s.more),
                );
        }
        final category = index <= system.length
            ? system[index - 1]
            : matches[index - system.length - 1];
        final selected = category.id == widget.selected;
        return ListTile(
          key: ValueKey(category.id),
          selected: selected,
          leading: Icon(
            selected ? Icons.radio_button_checked : Icons.radio_button_off,
          ),
          title: MetadataLabel(_label(s, category), maxLines: 2),
          onTap: _changed
              ? null
              : () {
                  if (!_changed &&
                      (category.id <= 0 || _items.contains(category)) &&
                      widget.current?.call() != false &&
                      ModalRoute.isCurrentOf(context) == true) {
                    Navigator.pop(context, category);
                  }
                },
        );
      },
    );
    if (!_filterAvailable) return list;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg),
          child: TextField(
            controller: _query,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.search,
            onChanged: _filter,
            decoration: InputDecoration(
              labelText: s.bookFlowFilterLoadedCategories,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _query,
                builder: (_, input, _) => input.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: s.clearSearch,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _query.clear();
                          _filter('');
                        },
                      ),
              ),
            ),
          ),
        ),
        Flexible(child: list),
      ],
    );
  }
}
