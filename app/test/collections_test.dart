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
      await tester.tap(find.byTooltip('Create category'));
      await tester.pumpAndSettle();
      expect(find.text('Travel'), findsOneWidget);
      final category = (await library.collections()).single;
      expect(await library.members(category.id), {book.id});
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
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
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect((await library.collections()), isEmpty);
      expect((await library.books()).length, 3);
    },
  );
}
