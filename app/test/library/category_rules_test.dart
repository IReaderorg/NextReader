import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/data/category_rules_store.dart';
import 'package:nextreader/features/library/domain/category_rules.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/collections_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'CategoryAutoRule evaluates all rule kinds and persists via store',
    () async {
      const book = Book(
        id: 1,
        title: 'Chronicles of the Iron Wolf',
        author: 'Erika Vance',
        count: 150,
        downloaded: 20,
        favorite: true,
        chapter: 150,
        progress: 0,
        lastRead: 100,
      );

      expect(
        const CategoryAutoRule(
          id: '1',
          categoryId: 10,
          kind: CategoryRuleKind.titleContains,
          value: 'iron wolf',
        ).matches(book),
        isTrue,
      );
      expect(
        const CategoryAutoRule(
          id: '2',
          categoryId: 10,
          kind: CategoryRuleKind.authorContains,
          value: 'vance',
        ).matches(book),
        isTrue,
      );
      expect(
        const CategoryAutoRule(
          id: '3',
          categoryId: 10,
          kind: CategoryRuleKind.favoritesOnly,
        ).matches(book),
        isTrue,
      );
      expect(
        const CategoryAutoRule(
          id: '4',
          categoryId: 10,
          kind: CategoryRuleKind.downloadedOnly,
        ).matches(book),
        isTrue,
      );
      expect(
        const CategoryAutoRule(
          id: '5',
          categoryId: 10,
          kind: CategoryRuleKind.finishedOnly,
        ).matches(book),
        isTrue,
      );
      expect(
        const CategoryAutoRule(
          id: '6',
          categoryId: 10,
          kind: CategoryRuleKind.minChapters,
          value: '100',
        ).matches(book),
        isTrue,
      );

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesCategoryRulesStore(prefs);
      const savedRule = CategoryAutoRule(
        id: 'rule-alpha',
        categoryId: 10,
        kind: CategoryRuleKind.titleContains,
        value: 'alpha',
      );
      await store.saveRule(savedRule);

      final reopened = SharedPreferencesCategoryRulesStore(prefs);
      final loaded = await reopened.loadRules();
      expect(loaded.length, 1);
      expect(loaded.first.describe(), 'Title contains “alpha”');

      await reopened.deleteForCategory(10);
      expect(await reopened.loadRules(), isEmpty);
    },
  );

  testWidgets(
    'CollectionsSheet creates a category, saves an auto-rule, and assigns matching books',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesCategoryRulesStore(prefs);
      final library = PreviewLibrary();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: CollectionsSheet(library: library, rulesStore: store),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Create category "Rainy Reads"
      await tester.enterText(
        find.widgetWithText(TextField, 'New category'),
        'Rainy Reads',
      );
      await tester.tap(find.byTooltip('Create category'));
      await tester.pumpAndSettle();

      expect(find.text('Rainy Reads'), findsOneWidget);
      expect(find.text('Smart categories'), findsOneWidget);

      // Attach auto-rule matching "Atlas" (matches "An Atlas of Rain" in PreviewLibrary)
      await tester.tap(find.byTooltip('Auto-rule'));
      await tester.pumpAndSettle();

      expect(find.text('Auto-rule for Rainy Reads'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Title keyword'),
        'Atlas',
      );
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();

      expect(find.text('Title contains “Atlas”'), findsOneWidget);
      expect(find.text('Apply 1 auto-rule'), findsOneWidget);

      await tester.tap(find.text('Apply 1 auto-rule'));
      await tester.pumpAndSettle();

      final categories = await library.collections();
      final rainy = categories.firstWhere((c) => c.name == 'Rainy Reads');
      final members = await library.members(rainy.id);
      expect(members.length, 1);
    },
  );
}
