import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/preview.dart';

import 'support/category_rules_fixture.dart';

void main() {
  testWidgets(
    'create a collection from a book, filter, and remove the collection safely',
    (tester) async {
      final library = PreviewLibrary();
      final book = (await library.books()).singleWhere(
        (item) => item.title == 'Wild Orchard',
      );
      final store = CategoryRulesFixture(library);
      final services = AppServices.create(categoryRules: store);
      addTearDown(services.dispose);
      await tester.pumpWidget(NextReader(library: library, services: services));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wild Orchard').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Organize book'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Travel');
      // Rebuild the Create button with the non-empty draft before tapping.
      await tester.pump();
      await tester.tap(find.byTooltip('Create category'));
      await tester.pumpAndSettle();
      expect(find.text('Travel'), findsOneWidget);
      final category = (await library.collections()).single;
      expect(category.name, 'Travel');
      expect(await library.members(category.id), {book.id});
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'Travel'),
            )
            .value,
        isTrue,
      );
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Categories'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Travel').last);
      await tester.pumpAndSettle();
      expect(find.text('Wild Orchard'), findsWidgets);
      expect(find.text('The Night Ferry'), findsNothing);
      await tester.tap(find.byTooltip('Categories'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete category'));
      await tester.pumpAndSettle();
      expect(find.text('The books will stay in your library.'), findsOneWidget);
      expect(await library.members(category.id), {book.id});
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect((await library.collections()), isEmpty);
      expect(await library.members(category.id), isEmpty);
      final remaining = await library.books();
      expect(remaining, hasLength(3));
      expect(remaining.map((item) => item.id), contains(book.id));
    },
  );
}
