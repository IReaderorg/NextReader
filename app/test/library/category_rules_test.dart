import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/category_rules.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/collections_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import '../support/category_rules_fixture.dart';

Future<void> _render(
  WidgetTester tester,
  CategoryRulesFixture store, {
  String locale = 'en',
  double scale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(locale),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      theme: ThemeData.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: CollectionsSheet(library: store.library, rulesStore: store),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _compact(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(320, 720)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _approveRule(
  WidgetTester tester,
  CategoryRulesFixture store,
  String category,
) async {
  final s = tester.element(find.byType(CollectionsSheet)).l10n;
  final reads = store.reads;
  final applies = store.applies;
  await tester.tap(find.text(s.categoryRuleApply(1)));
  // The sheet stays busy while its approval dialog is open.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  final dialog = find.byType(AlertDialog);
  expect(find.text(s.bookFlowRulesScope), findsOneWidget);
  expect(find.text(s.categoryRuleSmartCount(category, 0)), findsOneWidget);
  expect(store.reads, reads);
  expect(store.applies, applies);
  await tester.tap(find.descendant(of: dialog, matching: find.text(s.apply)));
  await tester.pumpAndSettle();
  expect(store.applies, applies + 1);
  // Legacy stores recheck the approved rules, then refresh the overview.
  expect(store.reads, reads + 2);
}

void main() {
  testWidgets('editing one migrated rule keeps its siblings intact', (
    tester,
  ) async {
    final library = PreviewLibrary();
    final category = await library.createCollection('Travel');
    final store = CategoryRulesFixture(library);
    final first = await store.saveRule(
      CategoryAutoRule(
        categoryId: category,
        kind: CategoryRuleKind.titleContains,
        value: 'Atlas',
      ),
    );
    final second = await store.saveRule(
      CategoryAutoRule(
        categoryId: category,
        kind: CategoryRuleKind.favoritesOnly,
      ),
    );
    await _render(tester, store);
    expect(find.text('Apply 2 auto-rules'), findsOneWidget);
    await tester.tap(find.byTooltip('Auto-rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title contains “Atlas”'));
    await tester.pumpAndSettle();
    expect(find.text('Atlas'), findsOneWidget);
    await tester.tap(find.text('Remove rule'));
    await tester.pumpAndSettle();
    expect(store.rules, isNot(contains(first.id)));
    expect(store.rules.values.single, same(second));
    expect(find.text('Apply 1 auto-rule'), findsOneWidget);
  });

  testWidgets('Spanish categories use the app locale on narrow screens', (
    tester,
  ) async {
    _compact(tester);
    final library = PreviewLibrary();
    await library.createCollection('Travel');
    final store = CategoryRulesFixture(library)
      ..smartCounts[SmartCategory.uncategorized] = 37;
    await _render(tester, store, locale: 'es', scale: 1.4);
    expect(find.text('Nueva categoría'), findsOneWidget);
    expect(find.text('Smart categories'), findsNothing);
    final smart = find.text('Categorías inteligentes');
    await tester.tap(smart);
    await tester.pumpAndSettle();
    expect(find.text('Sin categoría (37)'), findsOneWidget);
    await tester.tap(smart);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Regla automática'));
    await tester.pumpAndSettle();
    expect(find.text('Regla automática para Travel'), findsOneWidget);
    expect(find.text('Save rule'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one overview load, single apply action and updated results', (
    tester,
  ) async {
    final library = PreviewLibrary();
    final store = CategoryRulesFixture(library);
    await _render(tester, store);
    expect(store.reads, 1);
    await tester.enterText(
      find.widgetWithText(TextField, 'New category'),
      'Rainy Reads',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Create category'));
    await tester.pumpAndSettle();
    expect(store.reads, 2);
    expect(find.text('Rainy Reads'), findsOneWidget);
    expect(find.text('Smart categories'), findsOneWidget);
    await tester.tap(find.byTooltip('Auto-rule'));
    await tester.pumpAndSettle();
    expect(find.text('Auto-rule for Rainy Reads'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Title keyword'),
      'Atlas',
    );
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    expect(store.submitted!.id, isEmpty);
    expect(store.submitted!.updatedAtMs, 0);
    expect(find.text('Title contains “Atlas”'), findsOneWidget);
    expect(find.text('Apply 1 auto-rule'), findsOneWidget);
    expect(store.reads, 3);
    await _approveRule(tester, store, 'Rainy Reads');
    expect(store.applies, 1);
    expect(store.reads, 5);
    expect(
      find.text('New category assignments · 1. Rules checked · 1.'),
      findsOneWidget,
    );
    store.result = (assigned: 0, rulesEvaluated: 1);
    await _approveRule(tester, store, 'Rainy Reads');
    expect(find.text('No new matches.'), findsOneWidget);
    await tester.tap(find.byTooltip('Auto-rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable this rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    expect(store.submitted!.updatedAtMs, 1);
    expect(store.submitted!.enabled, isFalse);
    expect(find.text('Apply 1 auto-rule'), findsNothing);
    expect(find.text('Title contains “Atlas” (disabled)'), findsOneWidget);
  });

  testWidgets(
    'keeps a failed draft open and never reports success on write failures',
    (tester) async {
      final library = PreviewLibrary();
      await library.createCollection('Travel');
      final store = CategoryRulesFixture(library)
        ..readFailure = StateError('source-private');
      await _render(tester, store);
      expect(find.text('Could not load categories.'), findsOneWidget);
      store.readFailure = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(store.reads, 2);
      await tester.tap(find.byTooltip('Auto-rule'));
      await tester.pumpAndSettle();
      store.saveFailure = const CategoryRuleFailure(
        CategoryRuleIssue.keyword,
        'source-private',
      );
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a keyword to match.'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Title keyword'),
        'Moon',
      );
      store.saveFailure = StateError('source-private');
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(find.text('Moon'), findsOneWidget);
      expect(find.text('Could not save the rule. Try again.'), findsOneWidget);
      expect(find.textContaining('source-private'), findsNothing);
      expect(find.textContaining('Auto-rule saved'), findsNothing);
      store.saveFailure = null;
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(find.text('Auto-rule saved for Travel.'), findsOneWidget);
      store.applyFailure = const CategoryRuleFailure(
        CategoryRuleIssue.membershipLimit,
        'source-private',
      );
      await _approveRule(tester, store, 'Travel');
      expect(
        find.text('Too many category assignments. No changes were made.'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Auto-rule'));
      await tester.pumpAndSettle();
      store.removeFailure = const CategoryRuleFailure(
        CategoryRuleIssue.conflict,
        'source-private',
      );
      await tester.tap(find.text('Remove rule'));
      await tester.pumpAndSettle();
      expect(find.textContaining('This rule changed.'), findsOneWidget);
      expect(find.text('Auto-rule removed.'), findsNothing);
      expect(find.text('Remove rule'), findsNothing);
      store.removeFailure = null;
      await tester.tap(find.text('Load latest rule'));
      await tester.pumpAndSettle();
      expect(find.text('Moon'), findsOneWidget);
      expect(store.rules, hasLength(1));
      await tester.tap(find.text('Remove rule'));
      await tester.pumpAndSettle();
      expect(find.text('Auto-rule removed.'), findsOneWidget);
      expect(find.textContaining('source-private'), findsNothing);
      expect(store.rules, isEmpty);
    },
  );

  testWidgets('RTL and large text retain the rule editor and action labels', (
    tester,
  ) async {
    _compact(tester);
    final library = PreviewLibrary();
    final id = await library.createCollection('سفر');
    final store = CategoryRulesFixture(library);
    await store.saveRule(
      CategoryAutoRule(categoryId: id, kind: CategoryRuleKind.favoritesOnly),
    );
    await _render(tester, store, locale: 'fa', scale: 1.6);
    await tester.tap(find.byTooltip('قانون خودکار'));
    await tester.pumpAndSettle();
    expect(find.text('ذخیرهٔ قانون'), findsOneWidget);
    expect(find.text('Save rule'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
