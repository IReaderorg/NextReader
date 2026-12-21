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

/// The same selection and sort are applied to every category and to global
/// title/author searches. Rules are combined with AND.
final class ShelfView {
  ShelfView({
    this.order = ShelfOrder.title,
    this.ascending = true,
    Map<ShelfRule, bool> filters = const {},
    Set<ShelfDisplay> overrides = const {},
    this.category = 0,
  }) : filters = Map.unmodifiable(filters),
       _overrides = Set.unmodifiable(overrides);

  final Set<ShelfDisplay> _overrides;
  final int category;

  bool show(ShelfDisplay option) =>
      option.initial != _overrides.contains(option);

  ShelfView _copy({
    ShelfOrder? order,
    bool? ascending,
    Map<ShelfRule, bool>? filters,
    Set<ShelfDisplay>? overrides,
    int? category,
  }) => ShelfView(
    order: order ?? this.order,
    ascending: ascending ?? this.ascending,
    filters: filters ?? this.filters,
    overrides: overrides ?? _overrides,
    category: category ?? this.category,
  );

  ShelfView get archive => _copy(
    category: 0,
    filters: const {ShelfRule.archived: true},
  );

  ShelfView inCategory(int id) => _copy(category: id);
  ShelfView toggleDisplay(ShelfDisplay option) {
    final next = {..._overrides};
    if (!next.add(option)) next.remove(option);
    return _copy(overrides: next);
  }

  final ShelfOrder order;
  final bool ascending;
  final Map<ShelfRule, bool> filters;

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
    return _copy(filters: next);
  }

  ShelfView sortBy(ShelfOrder value) => _copy(
    order: value,
    ascending: value != order || !ascending,
    filters: filters,
  );

  String encode() => [
    'v1',
    order.name,
    ascending ? 'asc' : 'desc',
    if (category != 0) '@$category',
    for (final option in ShelfDisplay.values)
      if (_overrides.contains(option)) '~${option.name}',
    for (final rule in ShelfRule.values)
      if (filters.containsKey(rule))
        '${filters[rule]! ? "+" : "-"}${rule.name}',
  ].join('/');

  static ShelfView decode(String value) {
    if (value.isEmpty || value.length > 256) return ShelfView();
    final parts = value.split('/');
    if (parts.length < 3 ||
        parts[0] != 'v1' ||
        !const {'asc', 'desc'}.contains(parts[2])) {
      return ShelfView();
    }
    final order = ShelfOrder.values.asNameMap()[parts[1]];
    if (order == null) return ShelfView();
    final filters = <ShelfRule, bool>{};
    final rules = ShelfRule.values.asNameMap();
    int category = 0;
    final overrides = <ShelfDisplay>{};
    for (final item in parts.skip(3)) {
      if (item.startsWith('@')) {
        category = int.tryParse(item.substring(1)) ?? 0;
        final validSmart = category < 0 && SmartCategory.byId(category) != null;
        final validUser = category > 0 && category <= 0xffffffff;
        if (!validSmart && !validUser) return ShelfView();
        continue;
      }
      if (item.startsWith('~')) {
        final option = ShelfDisplay.values.asNameMap()[item.substring(1)];
        if (option == null || !overrides.add(option)) return ShelfView();
        continue;
      }
      if (item.length < 2 || !const {'+', '-'}.contains(item[0])) {
        return ShelfView();
      }
      final rule = rules[item.substring(1)];
      if (rule == null || filters.containsKey(rule)) return ShelfView();
      filters[rule] = item[0] == '+';
    }
    return ShelfView(
      order: order,
      ascending: parts[2] == 'asc',
      filters: filters,
      category: category,
      overrides: overrides,
    );
  }
}
