import 'package:nextreader/features/library/domain/category_rules.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';

/// A controlled snapshot for widget tests. The real matching and migrations
/// are exercised against the native store, without a Dart rules interpreter.
class CategoryRulesFixture implements CategoryRulesStore {
  CategoryRulesFixture(this.library);
  final LibraryRepository library;
  final rules = <String, CategoryAutoRule>{};
  final smartCounts = <SmartCategory, int>{};
  CategoryAutoRule? submitted;
  Object? readFailure;
  Object? saveFailure;
  Object? removeFailure;
  Object? applyFailure;
  int reads = 0;
  int applies = 0;
  int stamp = 0;
  int? lastBook;
  RuleApplication result = (assigned: 1, rulesEvaluated: 1);

  @override
  Future<CategoryOverview> overview({int? bookId}) async {
    reads++;
    lastBook = bookId;
    if (readFailure case final failure?) throw failure;
    final categories = <CategoryEntry>[];
    for (final category in await library.collections()) {
      final members = await library.members(category.id);
      categories.add((
        category: category,
        memberCount: members.length,
        checked: members.contains(bookId),
      ));
    }
    return (
      categories: categories,
      smartCounts: smartCounts,
      rules: rules.values.toList(),
    );
  }

  @override
  Future<CategoryAutoRule> saveRule(CategoryAutoRule rule) async {
    submitted = rule;
    if (saveFailure case final failure?) throw failure;
    stamp++;
    final id = rule.id.isEmpty ? 'test-$stamp' : rule.id;
    return rules[id] = CategoryAutoRule(
      id: id,
      categoryId: rule.categoryId,
      updatedAtMs: stamp,
      kind: rule.kind,
      value: rule.value,
      enabled: rule.enabled,
    );
  }

  @override
  Future<void> deleteRule(CategoryAutoRule rule) async {
    if (removeFailure case final failure?) throw failure;
    rules.remove(rule.id);
  }

  @override
  Future<RuleApplication> applyRules() async {
    applies++;
    if (applyFailure case final failure?) throw failure;
    return result;
  }
}
