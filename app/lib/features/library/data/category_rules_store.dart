import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/category_rules.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_view.dart';

final class EngineCategoryRulesStore
    implements
        ReviewedCategoryRules,
        BatchCategoryStore,
        DefaultCategoryStore,
        CategoryOrderStore {
  EngineCategoryRulesStore({String? database}) : _db = EngineDatabase(database);
  final EngineDatabase _db;

  CategoryOrder _order(wire.CategoryOrder value) =>
      (ids: List<int>.unmodifiable(value.ids), showEmpty: value.showEmpty);

  @override
  Future<CategoryOrder> categoryOrder() async =>
      _order(await api.categoryOrder(db: await _db.path));

  @override
  Future<CategoryOrder> reorderCategories(
    CategoryOrder expected,
    List<int> ids, {
    required bool showEmpty,
  }) async => _order(
    await api.categoryReorder(
      db: await _db.path,
      expected: wire.CategoryOrder(
        ids: Uint32List.fromList(expected.ids),
        showEmpty: expected.showEmpty,
      ),
      ids: Uint32List.fromList(ids),
      showEmpty: showEmpty,
    ),
  );

  @override
  Future<Collection> current() async {
    final row = await api.categoryDefault(db: await _db.path);
    return Collection(row.id, row.name);
  }

  @override
  Future<Collection> choose(int expected, int choice) => _edit(() async {
    final row = await api.categoryChooseDefault(
      db: await _db.path,
      expected: expected,
      choice: choice,
    );
    return Collection(row.id, row.name);
  });

  @override
  Future<List<Collection>> page(int offset, int limit) async => [
    for (final row in await api.categoryPage(
      db: await _db.path,
      offset: offset,
      limit: limit,
    ))
      Collection(row.id, row.name),
  ];

  @override
  Future<Set<int>?> pendingBatch(List<int> books) => _edit(() async {
    final Future<Uint32List?> pending = api.categoryPendingBatch(
      db: await _db.path,
      books: Uint32List.fromList(books),
    );
    return (await pending)?.toSet();
  });

  @override
  Future<void> finishBatch(List<int> books, Collection? chosen) => _edit(
    () async => api.categoryFinishBatch(
      db: await _db.path,
      books: Uint32List.fromList(books),
      categoryId: chosen?.id,
      expectedName: chosen?.name,
    ),
  );

  @override
  Future<bool> pending(int book) async =>
      api.categoryPending(db: await _db.path, bookId: book);

  @override
  Future<void> finish(int book, int? category) => _edit(
    () async => api.categoryFinish(
      db: await _db.path,
      bookId: book,
      categoryId: category,
    ),
  );

  CategoryAutoRule _fromWire(wire.CategoryRuleRecord row) => CategoryAutoRule(
    id: row.id,
    categoryId: row.categoryId,
    kind: CategoryRuleKind.values.byName(row.kind.name),
    value: row.value,
    enabled: row.enabled,
    updatedAtMs: row.updatedAtMs,
  );

  CategoryEntry _category(wire.CategoryEntry entry) => (
    category: Collection(entry.id, entry.name),
    memberCount: entry.memberCount,
    checked: entry.checked,
  );

  @override
  Future<CategoryApplicationReview?> reviewApplication() => _edit(() async {
    // Older HTTP hosts may not have a reviewed plan. Native always returns one.
    final Future<wire.CategoryApplicationReview?> request = api
        .reviewCategoryRules(db: await _db.path);
    final plan = await request;
    if (plan == null) return null;
    return (
      previewId: plan.previewId,
      assigned: plan.assigned,
      rules: plan.rules.map(_fromWire).toList(growable: false),
      categories: plan.categories.map(_category).toList(growable: false),
    );
  });

  @override
  Future<RuleApplication> applyReviewed(String previewId) => _edit(() async {
    final result = await api.applyCategoryRulesReviewed(
      db: await _db.path,
      previewId: previewId,
    );
    return (assigned: result.assigned, rulesEvaluated: result.rulesEvaluated);
  });

  @override
  Future<CategoryOverview> overview({int? bookId}) async {
    final data = await api.categoryOverview(db: await _db.path, bookId: bookId);
    return (
      categories: data.categories.map(_category).toList(growable: false),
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
