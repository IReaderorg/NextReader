enum ShelfRule {
  unread,
  finished,
  downloaded,
  inProgress,
  favorites,
  archived,
  pinned,
  started,
  completed,
}

enum ShelfOrder {
  title,
  lastRead,
  dateAdded,
  unread,
  total,
  author,
  progress,
  source,
  dateFetched,
  lastUpdated,
}

enum ShelfDisplay {
  read,
  unread,
  downloaded,
  shortcut,
  tabs,
  all,
  hideCategorized(false),
  smartCategories(false),
  counts,
  resume(false),
  local(false),
  language(false),
  total(false);

  const ShelfDisplay([this.initial = true]);
  final bool initial;
}

/// Built-in automatic categories use negative IDs so they never collide with
/// user-created SQLite categories (which have positive IDs) or `Collection.all` (0).
enum SmartCategory {
  inProgress(-1),
  unread(-2),
  downloaded(-3),
  finished(-4),
  favorites(-5),
  uncategorized(-6);

  const SmartCategory(this.id);
  final int id;

  static SmartCategory? byId(int id) {
    for (final value in values) {
      if (value.id == id) return value;
    }
    return null;
  }
}

// The state string uses one character per ShelfRule in declaration order.
// Append new rules at the end so existing v2 positions remain stable.
typedef _ShelfChoice = ({ShelfOrder order, bool ascending, String states});

/// Sort and filters normally apply everywhere. With per-category choices,
/// All supplies the defaults and display preferences remain global.
final class ShelfView {
  ShelfView({
    ShelfOrder order = ShelfOrder.title,
    bool ascending = true,
    Map<ShelfRule, bool> filters = const {},
    Set<ShelfDisplay> overrides = const {},
    int category = 0,
  }) : this._(
         (order: order, ascending: ascending, states: _states(filters)),
         Set.unmodifiable(overrides),
         category,
         null,
       );

  ShelfView._(this._all, this._overrides, this.category, this._choices);

  final _ShelfChoice _all;
  final Set<ShelfDisplay> _overrides;
  final int category;

  // Private, copy on edit. Switching tabs and changing badges share the
  // same choices, and only the active view materializes a filter map.
  final Map<int, _ShelfChoice>? _choices;
  late final _ShelfChoice _active = _choices?[category] ?? _all;

  bool get perCategory => _choices != null;
  bool get hasCategoryOverride => _choices?.containsKey(category) ?? false;
  ShelfOrder get order => _active.order;
  bool get ascending => _active.ascending;
  late final Map<ShelfRule, bool> filters = Map.unmodifiable({
    for (final rule in ShelfRule.values)
      if (_active.states[rule.index] != '.')
        rule: _active.states[rule.index] == '+',
  });

  static String _states(Map<ShelfRule, bool> filters) => [
    for (final rule in ShelfRule.values)
      switch (filters[rule]) {
        true => '+',
        false => '-',
        null => '.',
      },
  ].join();

  bool show(ShelfDisplay option) =>
      option.initial != _overrides.contains(option);

  // A transient query across the library, still ordered like the active tab.
  late final ShelfView archive = ShelfView(
    order: order,
    ascending: ascending,
    filters: const {ShelfRule.archived: true},
    overrides: _overrides,
  );

  ShelfView inCategory(int id) {
    if (id == category || (id != 0 && !_validCategory(id))) return this;
    return ShelfView._(_all, _overrides, id, _choices);
  }

  ShelfView toggleDisplay(ShelfDisplay option) {
    final next = {..._overrides};
    if (!next.add(option)) next.remove(option);
    return ShelfView._(_all, next, category, _choices);
  }

  ShelfView withPerCategory(bool enabled) => enabled == perCategory
      ? this
      : ShelfView._(_all, _overrides, category, enabled ? const {} : null);

  ShelfView resetCategory() => hasCategoryOverride ? _change(_all) : this;

  /// Call only with the full set of user categories, including empty tabs.
  ShelfView retainCategories(Iterable<int> ids) {
    final choices = _choices;
    if (choices == null || (category <= 0 && choices.isEmpty)) return this;
    final keep = ids is Set<int> ? ids : ids.toSet();
    final selected = category > 0 && !keep.contains(category) ? 0 : category;
    Map<int, _ShelfChoice>? retained;
    for (final id in choices.keys) {
      if (id > 0 && !keep.contains(id)) {
        (retained ??= {...choices}).remove(id);
      }
    }
    if (selected == category && retained == null) return this;
    return ShelfView._(_all, _overrides, selected, retained ?? choices);
  }

  ShelfView _change(_ShelfChoice next) {
    final choices = _choices;
    if (choices == null) return ShelfView._(next, _overrides, category, null);
    if (category == 0) {
      // If All catches up to an override it should inherit future changes.
      final retained = choices.containsValue(next)
          ? ({...choices}..removeWhere((_, value) => value == next))
          : choices;
      return ShelfView._(next, _overrides, 0, retained);
    }
    if (category > 0 &&
        !choices.containsKey(category) &&
        choices.length >= _maxNamed) {
      final smart = SmartCategory.values.where(
        (c) => choices.containsKey(c.id),
      );
      if (choices.length - smart.length >= _maxNamed) return this;
    }
    final updated = {...choices};
    if (next == _all) {
      updated.remove(category);
    } else {
      updated[category] = next;
    }
    return ShelfView._(_all, _overrides, category, updated);
  }

  ShelfView toggle(ShelfRule rule) {
    final next = {...filters};
    switch (next[rule]) {
      case null:
        next[rule] = true;
      case true:
        next[rule] = false;
      case false:
        next.remove(rule);
    }
    return _change((order: order, ascending: ascending, states: _states(next)));
  }

  ShelfView sortBy(ShelfOrder value) => _change((
    order: value,
    ascending: value != order || !ascending,
    states: _active.states,
  ));

  /// The viewport only depends on the active tab. Do not retain the full
  /// category preference history in each scroll-position key.
  late final String activeKey = _header('v1', _active);

  String _header(String version, _ShelfChoice choice) => [
    version,
    choice.order.name,
    choice.ascending ? 'asc' : 'desc',
    if (category != 0) '@$category',
    for (final option in ShelfDisplay.values)
      if (_overrides.contains(option)) '~${option.name}',
    for (final rule in ShelfRule.values)
      if (choice.states[rule.index] != '.')
        '${choice.states[rule.index]}${rule.name}',
  ].join('/');

  String encode() => _encoded;
  late final String _encoded = _serialize();

  String _serialize() {
    final choices = _choices;
    if (choices == null) return activeKey;
    final header = _header('v2', _all);
    if (choices.isEmpty) return header;
    final output = StringBuffer(header);
    for (final entry in choices.entries) {
      final choice = entry.value;
      output
        ..write('|${entry.key}:${choice.order.name}:')
        ..write(choice.ascending ? '+' : '-')
        ..write(choice.states);
    }
    return output.toString();
  }

  static final _orders = ShelfOrder.values.asNameMap();
  static final _rules = ShelfRule.values.asNameMap();
  static final _display = ShelfDisplay.values.asNameMap();

  // All 10,000 library categories and the smart tabs fit below the
  // preference store's per-value budget, including 10-digit SQLite IDs.
  static const _maxNamed = 10000;
  static const _maxEncoded = 384 * 1024;
  static final _entry = RegExp(
    r'^(-?[1-9][0-9]{0,9}):([a-zA-Z]+):([+-])([.+-]{9})$',
  );

  static bool _validCategory(int id) =>
      id > 0 ? id <= 0xffffffff : SmartCategory.byId(id) != null;

  static ShelfView decode(String value) {
    final extended = value.startsWith('v2/');
    if (value.isEmpty || value.length > (extended ? _maxEncoded : 256)) {
      return ShelfView();
    }
    var cursor = extended ? value.indexOf('|') : -1;
    final end = cursor < 0 ? value.length : cursor;
    if (end > 256) return ShelfView();
    final parts = value.substring(0, end).split('/');
    if (parts.length < 3 ||
        (!extended && parts[0] != 'v1') ||
        !const {'asc', 'desc'}.contains(parts[2])) {
      return ShelfView();
    }
    final order = _orders[parts[1]];
    if (order == null) return ShelfView();
    final filters = <ShelfRule, bool>{};
    int category = 0;
    final overrides = <ShelfDisplay>{};
    for (final item in parts.skip(3)) {
      if (item.startsWith('@')) {
        if (extended && category != 0) return ShelfView();
        category = int.tryParse(item.substring(1)) ?? 0;
        if (!_validCategory(category) || (extended && item != '@$category')) {
          return ShelfView();
        }
        continue;
      }
      if (item.startsWith('~')) {
        final option = _display[item.substring(1)];
        if (option == null || !overrides.add(option)) return ShelfView();
        continue;
      }
      if (item.length < 2 || !const {'+', '-'}.contains(item[0])) {
        return ShelfView();
      }
      final rule = _rules[item.substring(1)];
      if (rule == null || filters.containsKey(rule)) return ShelfView();
      filters[rule] = item[0] == '+';
    }
    final all = (
      order: order,
      ascending: parts[2] == 'asc',
      states: _states(filters),
    );
    if (!extended) return ShelfView._(all, overrides, category, null);

    // Walk one bounded record at a time instead of splitting an entire
    // untrusted value into arbitrary numbers of temporary strings.
    final choices = <int, _ShelfChoice>{};
    var named = 0;
    while (cursor >= 0) {
      final start = cursor + 1;
      cursor = value.indexOf('|', start);
      final stop = cursor < 0 ? value.length : cursor;
      if (stop - start > 38) return ShelfView();
      final entry = _entry.firstMatch(value.substring(start, stop));
      if (entry == null || entry.end != stop - start) return ShelfView();
      final id = int.parse(entry[1]!);
      final sort = _orders[entry[2]];
      if (sort == null || !_validCategory(id) || choices.containsKey(id)) {
        return ShelfView();
      }
      if (id > 0 && ++named > _maxNamed) return ShelfView();
      choices[id] = (
        order: sort,
        ascending: entry[3] == '+',
        states: entry[4]!.padRight(ShelfRule.values.length, '.'),
      );
    }
    choices.removeWhere((_, choice) => choice == all);
    return ShelfView._(all, overrides, category, choices);
  }
}
