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
Future<void> askBookCategory(BuildContext context, Book book) async {
  final store = AppServicesScope.maybeOf(context)?.categoryRules;
  if (store is! DefaultCategoryStore) return;
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  bool current() =>
      context.mounted &&
      identical(AppServicesScope.maybeOf(context)?.categoryRules, store) &&
      security?.sealed != true &&
      session == security?.coverSession;
  if (!current()) return;
  final choices = store as DefaultCategoryStore;
  try {
    if (!await choices.pending(book.id) || !context.mounted || !current()) {
      return;
    }
    final result = await sheet<int>(
      context,
      _Picker(store: choices, title: book.title),
    );
    if (current()) await choices.finish(book.id, result == 0 ? null : result);
  } catch (_) {
    if (context.mounted && current()) notify(context, context.l10n.filingSaved);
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
    setState(() => _busy = true);
    try {
      final current = await store.current();
      if (!mounted || !identical(store, _store)) return;
      final selected = await sheet<int>(
        context,
        _Picker(store: store, selected: current.id),
      );
      if (!mounted || !identical(store, _store)) return;
      final result = selected == null || selected == current.id
          ? current
          : await store.choose(current.id, selected);
      if (mounted && identical(store, _store)) {
        setState(() => _current = result);
      }
    } catch (_) {
      if (mounted && identical(store, _store)) {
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
  const _Picker({required this.store, this.title, this.selected});
  final DefaultCategoryStore store;
  final String? title;
  final int? selected;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _items = <Collection>[];
  static const _page = 50;
  var _busy = false, _more = true, _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_busy || !_more) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final page = await widget.store.page(_items.length, _page);
      if (!mounted) return;
      _items.addAll(page);
      _more = page.length == _page;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final options = [
      if (widget.title == null) const Collection(-1, ''),
      const Collection(0, ''),
      ..._items,
    ];
    return ListView.builder(
      shrinkWrap: true,
      padding: Space.sheet,
      itemCount: options.length + 1 + (_more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Text(
              widget.title == null
                  ? s.filingDefaultChoice
                  : s.filingChoose(widget.title!),
              style: Theme.of(context).textTheme.titleLarge,
            ),
          );
        }
        if (index > options.length) {
          return _busy
              ? const LoadingBar()
              : TextButton(
                  onPressed: _load,
                  child: Text(_failed ? s.retry : s.more),
                );
        }
        final category = options[index - 1];
        final selected = category.id == widget.selected;
        return ListTile(
          selected: selected,
          leading: Icon(
            selected ? Icons.radio_button_checked : Icons.radio_button_off,
          ),
          title: MetadataLabel(_label(s, category), maxLines: 2),
          onTap: () => Navigator.pop(context, category.id),
        );
      },
    );
  }
}
