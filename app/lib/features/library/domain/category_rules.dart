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

abstract interface class CategoryRulesStore {
  Future<CategoryOverview> overview({int? bookId});
  Future<CategoryAutoRule> saveRule(CategoryAutoRule rule);
  Future<void> deleteRule(CategoryAutoRule rule);
  Future<RuleApplication> applyRules();
}
