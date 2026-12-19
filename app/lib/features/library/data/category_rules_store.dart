import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/category_rules.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';

final class EngineCategoryRulesStore implements CategoryRulesStore {
  EngineCategoryRulesStore({String? database}) : _db = EngineDatabase(database);
  final EngineDatabase _db;

  CategoryAutoRule _fromWire(wire.CategoryRuleRecord row) => CategoryAutoRule(
    id: row.id,
    categoryId: row.categoryId,
    kind: CategoryRuleKind.values.byName(row.kind.name),
    value: row.value,
    enabled: row.enabled,
    updatedAtMs: row.updatedAtMs,
  );

  @override
  Future<CategoryOverview> overview({int? bookId}) async {
    final data = await api.categoryOverview(db: await _db.path, bookId: bookId);
    return (
      categories: [
        for (final entry in data.categories)
          (
            category: Collection(entry.id, entry.name),
            memberCount: entry.memberCount,
            checked: entry.checked,
          ),
      ],
      rules: data.rules.map(_fromWire).toList(growable: false),
      smartCounts: {
        SmartCategory.inProgress: data.smart.inProgress,
        SmartCategory.unread: data.smart.unread,
        SmartCategory.downloaded: data.smart.downloaded,
        SmartCategory.finished: data.smart.finished,
        SmartCategory.favorites: data.smart.favorites,
        SmartCategory.uncategorized: data.smart.uncategorized,
      },
    );
  }

  @override
  Future<CategoryAutoRule> saveRule(CategoryAutoRule rule) => _edit(
    () async => _fromWire(
      await api.categoryRuleSave(
        db: await _db.path,
        entry: wire.CategoryRuleRecord(
          id: rule.id,
          categoryId: rule.categoryId,
          kind: wire.CategoryRuleKind.values.byName(rule.kind.name),
          value: rule.value,
          enabled: rule.enabled,
          updatedAtMs: rule.updatedAtMs,
        ),
      ),
    ),
  );

  @override
  Future<void> deleteRule(CategoryAutoRule rule) => _edit(
    () async => api.categoryRuleDelete(
      db: await _db.path,
      id: rule.id,
      updatedAtMs: rule.updatedAtMs,
    ),
  );

  Future<T> _edit<T>(Future<T> Function() run) async {
    try {
      return await run();
    } catch (error, stack) {
      // Both FRB and the server envelope preserve the engine's stable codes.
      final issue = switch (error.toString()) {
        'categoryRule.keyword' => CategoryRuleIssue.keyword,
        'categoryRule.threshold' => CategoryRuleIssue.threshold,
        'categoryRule.value' => CategoryRuleIssue.value,
        'categoryRule.conflict' => CategoryRuleIssue.conflict,
        'categoryRule.full' => CategoryRuleIssue.full,
        'categoryRule.membershipLimit' => CategoryRuleIssue.membershipLimit,
        _ => null,
      };
      if (issue == null) rethrow;
      Error.throwWithStackTrace(CategoryRuleFailure(issue, error), stack);
    }
  }

  @override
  Future<RuleApplication> applyRules() => _edit(() async {
    final result = await api.applyCategoryRules(db: await _db.path);
    return (assigned: result.assigned, rulesEvaluated: result.rulesEvaluated);
  });
}
