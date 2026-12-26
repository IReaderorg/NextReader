import 'library.dart';
import 'shelf/shelf_view.dart';

enum CategoryRuleKind {
  titleContains,
  authorContains,
  favoritesOnly,
  downloadedOnly,
  finishedOnly,
  minChapters,
}

/// An empty ID and zero revision denote a draft. Only the engine assigns IDs.
final class CategoryAutoRule {
  const CategoryAutoRule({
    this.id = '',
    required this.categoryId,
    required this.kind,
    this.value = '',
    this.enabled = true,
    this.updatedAtMs = 0,
  });

  final String id;
  final int categoryId;
  final CategoryRuleKind kind;
  final String value;
  final bool enabled;
  final int updatedAtMs;
}

typedef CategoryEntry = ({Collection category, int memberCount, bool checked});

typedef CategoryOverview = ({
  List<CategoryEntry> categories,
  List<CategoryAutoRule> rules,
  Map<SmartCategory, int> smartCounts,
});

typedef RuleApplication = ({int assigned, int rulesEvaluated});

/// Approval covers this exact set of enabled rules and missing assignments.
typedef CategoryApplicationReview = ({
  String previewId,
  int assigned,
  List<CategoryAutoRule> rules,
  List<CategoryEntry> categories,
});

abstract interface class ReviewedCategoryRules implements CategoryRulesStore {
  /// Only older servers return null, before the user has reviewed anything.
  Future<CategoryApplicationReview?> reviewApplication();
  Future<RuleApplication> applyReviewed(String previewId);
}

enum CategoryRuleIssue {
  keyword,
  threshold,
  value,
  conflict,
  full,
  membershipLimit,
}

final class CategoryRuleFailure implements Exception {
  const CategoryRuleFailure(this.issue, this.cause);

  final CategoryRuleIssue issue;
  final Object cause;
}

abstract interface class DefaultCategoryStore {
  Future<Collection> current();
  Future<Collection> choose(int expected, int choice);
  Future<List<Collection>> page(int offset, int limit);
  Future<bool> pending(int book);
  Future<void> finish(int book, int? category);
}

/// Optional batch support. Null from [pendingBatch] means the connected
/// server has only the original per-book prompt operations.
abstract interface class BatchCategoryStore {
  Future<Set<int>?> pendingBatch(List<int> books);
  Future<void> finishBatch(List<int> books, Collection? chosen);
}

abstract interface class CategoryRulesStore {
  Future<CategoryOverview> overview({int? bookId});
  Future<CategoryAutoRule> saveRule(CategoryAutoRule rule);
  Future<void> deleteRule(CategoryAutoRule rule);
  Future<RuleApplication> applyRules();
}

/// The complete ordered set of user category IDs and their shelf visibility.
/// The built-in All tab and smart categories never enter this list.
typedef CategoryOrder = ({List<int> ids, bool showEmpty});

abstract interface class CategoryOrderStore {
  Future<CategoryOrder> categoryOrder();
  Future<CategoryOrder> reorderCategories(
    CategoryOrder expected,
    List<int> ids, {
    required bool showEmpty,
  });
}
