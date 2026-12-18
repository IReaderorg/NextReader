import 'library.dart';

enum CategoryRuleKind {
  titleContains,
  authorContains,
  favoritesOnly,
  downloadedOnly,
  finishedOnly,
  minChapters,
}

/// User-defined automatic category assignment rule.
final class CategoryAutoRule {
  const CategoryAutoRule({
    required this.id,
    required this.categoryId,
    required this.kind,
    this.value = '',
    this.enabled = true,
  });

  final String id;
  final int categoryId;
  final CategoryRuleKind kind;
  final String value;
  final bool enabled;

  bool matches(Book book) {
    if (!enabled) return false;
    final needle = value.trim().toLowerCase();
    return switch (kind) {
      CategoryRuleKind.titleContains =>
        needle.isNotEmpty && book.title.toLowerCase().contains(needle),
      CategoryRuleKind.authorContains =>
        needle.isNotEmpty && book.author.toLowerCase().contains(needle),
      CategoryRuleKind.favoritesOnly => book.favorite,
      CategoryRuleKind.downloadedOnly => (book.downloaded ?? 0) > 0,
      CategoryRuleKind.finishedOnly => book.finished,
      CategoryRuleKind.minChapters => () {
        final min = int.tryParse(needle);
        return min != null && min > 0 && book.count >= min;
      }(),
    };
  }

  String describe() => switch (kind) {
    CategoryRuleKind.titleContains => 'Title contains “${value.trim()}”',
    CategoryRuleKind.authorContains => 'Author contains “${value.trim()}”',
    CategoryRuleKind.favoritesOnly => 'Favorite books',
    CategoryRuleKind.downloadedOnly => 'Has offline chapters',
    CategoryRuleKind.finishedOnly => 'Finished books',
    CategoryRuleKind.minChapters => 'At least ${value.trim()} chapters',
  };

  Map<String, Object?> toJson() => {
    'id': id,
    'categoryId': categoryId,
    'kind': kind.name,
    'value': value,
    'enabled': enabled,
  };

  static CategoryAutoRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final categoryId = raw['categoryId'];
    final kindRaw = raw['kind'];
    if (id is! String ||
        id.isEmpty ||
        categoryId is! int ||
        categoryId <= 0 ||
        kindRaw is! String) {
      return null;
    }
    final kind = CategoryRuleKind.values
        .where((k) => k.name == kindRaw)
        .firstOrNull;
    if (kind == null) return null;
    return CategoryAutoRule(
      id: id,
      categoryId: categoryId,
      kind: kind,
      value: raw['value'] is String ? raw['value'] as String : '',
      enabled: raw['enabled'] != false,
    );
  }
}

abstract interface class CategoryRulesStore {
  Future<List<CategoryAutoRule>> loadRules();
  Future<void> saveRule(CategoryAutoRule rule);
  Future<void> deleteRule(String id);
  Future<void> deleteForCategory(int categoryId);
}

/// Evaluates all enabled automatic rules against the library and assigns
/// matching books into their target categories without duplicating existing
/// memberships.
Future<({int assigned, int rulesEvaluated})> applyCategoryRules(
  LibraryRepository library,
  List<CategoryAutoRule> rules,
) async {
  final active = [
    for (final r in rules)
      if (r.enabled) r,
  ];
  if (active.isEmpty) return (assigned: 0, rulesEvaluated: 0);
  final books = await library.books();
  final existingCollections = {
    for (final c in await library.collections()) c.id,
  };
  final byCategory = <int, Set<int>>{};
  for (final rule in active) {
    if (!existingCollections.contains(rule.categoryId)) continue;
    byCategory[rule.categoryId] ??= await library.members(rule.categoryId);
  }
  var assigned = 0;
  for (final rule in active) {
    final currentMembers = byCategory[rule.categoryId];
    if (currentMembers == null) continue;
    for (final book in books) {
      if (currentMembers.contains(book.id)) continue;
      if (rule.matches(book)) {
        await library.assign(rule.categoryId, book.id, true);
        currentMembers.add(book.id);
        assigned++;
      }
    }
  }
  return (assigned: assigned, rulesEvaluated: active.length);
}
