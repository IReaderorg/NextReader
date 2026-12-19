import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/generated/data/kv.dart' show KvEntry;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/data/category_rules_store.dart';
import 'package:nextreader/features/library/domain/category_rules.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';

Matcher _issue(CategoryRuleIssue issue) =>
    throwsA(isA<CategoryRuleFailure>().having((e) => e.issue, 'issue', issue));

void categoryRuleTests() {
  group('Category rules', () {
    late Directory dir;
    late NativeLibrary library;
    late String db;
    late EngineCategoryRulesStore store;
    late int book;
    late int category;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nextreader-rules-');
      addTearDown(() => dir.delete(recursive: true));
      db = '${dir.path}/library.sqlite3';
      library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      store = EngineCategoryRulesStore(database: db);
      book = (await library.saveBook('SÉANCE', 'Ada', [
        (title: 'Dawn', text: 'At dawn.'),
        (title: 'Dusk', text: 'At sunset.'),
      ])).id;
      category = await library.createCollection('Travel');
    });

    testWidgets('loads smart counts, applies once and retains rule revisions', (
      tester,
    ) async {
      final first = await store.saveRule(
        CategoryAutoRule(
          categoryId: category,
          kind: CategoryRuleKind.titleContains,
          value: ' séa ',
        ),
      );
      expect(first.id, isNotEmpty);
      expect(first.updatedAtMs, greaterThan(0));
      expect(first.value, 'séa');
      await library.releaseIdleConnections();
      final reopened = EngineCategoryRulesStore(database: db);
      final initial = await reopened.overview();
      expect(initial.rules.single.id, first.id);
      expect(initial.smartCounts[SmartCategory.uncategorized], 1);
      expect(initial.smartCounts[SmartCategory.downloaded], 1);
      expect(initial.categories.single.memberCount, 0);
      expect(await reopened.applyRules(), (assigned: 1, rulesEvaluated: 1));
      expect(await store.applyRules(), (assigned: 0, rulesEvaluated: 1));
      final after = await store.overview(bookId: book);
      expect(after.categories.single.checked, isTrue);
      expect(after.categories.single.memberCount, 1);
      final changed = await reopened.saveRule(
        CategoryAutoRule(
          categoryId: category,
          id: first.id,
          updatedAtMs: first.updatedAtMs,
          kind: CategoryRuleKind.minChapters,
          value: '۲',
          enabled: false,
        ),
      );
      expect(changed.updatedAtMs, greaterThan(first.updatedAtMs));
      await expectLater(
        store.deleteRule(first),
        _issue(CategoryRuleIssue.conflict),
      );
      await expectLater(
        store.saveRule(first),
        _issue(CategoryRuleIssue.conflict),
      );
      expect(await store.applyRules(), (assigned: 0, rulesEvaluated: 0));
      await library.deleteCollection(category);
      expect((await store.overview()).rules, isEmpty);
      expect(await library.books(), hasLength(1));
    });

    testWidgets('reports engine validation errors without partial writes', (
      tester,
    ) async {
      await expectLater(
        store.saveRule(
          CategoryAutoRule(
            categoryId: category,
            kind: CategoryRuleKind.authorContains,
            value: '  ',
          ),
        ),
        _issue(CategoryRuleIssue.keyword),
      );
      await expectLater(
        store.saveRule(
          CategoryAutoRule(
            categoryId: category,
            kind: CategoryRuleKind.minChapters,
            value: '0',
          ),
        ),
        _issue(CategoryRuleIssue.threshold),
      );
      expect((await store.overview()).rules, isEmpty);
    });

    testWidgets(
      'imports the retired preference only once and never replays deleted rules',
      (tester) async {
        const key = 'flutter.categoryRules.v1';
        final payload = jsonEncode([
          {
            'id': 'rule-1',
            'categoryId': category,
            'kind': 'authorContains',
            'value': 'ada',
            'enabled': true,
          },
          {
            'id': 'rule-2',
            'categoryId': category,
            'kind': 'downloadedOnly',
            'value': '',
            'enabled': false,
          },
        ]);
        Future<void> snapshot() => api.kvImport(
          db: db,
          entries: [
            KvEntry(
              key: key,
              valueType: 'String',
              valueJson: jsonEncode(payload),
            ),
          ],
        );
        await snapshot();
        final rules = (await store.overview()).rules;
        expect(rules.map((r) => r.id), ['rule-1', 'rule-2']);
        expect(await store.applyRules(), (assigned: 1, rulesEvaluated: 1));
        expect(
          (await api.kvGetAll(db: db)).map((entry) => entry.key),
          isNot(contains(key)),
        );
        await store.deleteRule(rules.first);
        await snapshot();
        expect((await store.overview()).rules.single.id, 'rule-2');
        expect(await library.members(category), {book});
      },
    );

    testWidgets('restores by category name and requires explicit Apply', (
      tester,
    ) async {
      final source = await store.saveRule(
        CategoryAutoRule(
          categoryId: category,
          kind: CategoryRuleKind.downloadedOnly,
        ),
      );
      final archive = await library.backupBytes();
      final destination = NativeLibrary(
        database: '${dir.path}/restored.sqlite3',
      );
      addTearDown(destination.releaseIdleConnections);
      await destination.createCollection('Unrelated');
      final travel = await destination.createCollection('Travel');
      expect(travel, isNot(category));
      final rules = EngineCategoryRulesStore(database: destination.database);
      for (var i = 0; i < 2; i++) {
        await destination.restoreBytes('rules.nrb', archive, (_) async => true);
        final restored = (await rules.overview()).rules.single;
        expect(restored.id, source.id);
        expect(restored.categoryId, travel);
        expect(restored.updatedAtMs, source.updatedAtMs);
        expect(await destination.members(travel), isEmpty);
      }
      expect(await rules.applyRules(), (assigned: 1, rulesEvaluated: 1));
      expect(await destination.members(travel), hasLength(1));
    });
  });
}
