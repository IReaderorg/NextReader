import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/library_options.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'Filter, Sort and Display apply one durable view, and dismissal discards staged edits',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.update(shelfView: ShelfView(category: 42).encode());
      Future<void> tap(String label) async {
        final item = find.text(label);
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => sheet<ShelfView>(
                  context,
                  LibraryOptionsSheet(
                    settings: settings,
                    view: ShelfView.decode(settings.shelfView),
                  ),
                ),
                child: const Text('Options'),
              ),
            ),
          ),
        ),
      );
      await tap('Options');
      await tap('Unread');
      await tap('Completed');
      expect(find.text('Finished reading'), findsOneWidget);
      await tap('Completed');
      await tap('Completed');
      await tap('Downloaded');
      await tap('Downloaded');
      await tap('Sort');
      await tap('Last Updated');
      await tap('Date Fetched');
      await tap('Date Fetched');
      expect(find.text('Descending'), findsOneWidget);
      await tap('Source');
      await tap('Total Chapters');
      await tap('Total Chapters');
      await tap('Display');
      final vertical = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      );
      await tester.scrollUntilVisible(
        find.text('Read chapters'),
        140,
        scrollable: vertical,
      );
      await tap('Read chapters');
      await tester.scrollUntilVisible(
        find.text('Language'),
        140,
        scrollable: vertical,
      );
      await tap('Local');
      await tap('Language');
      expect(
        ShelfView.decode(settings.shelfView).show(ShelfDisplay.local),
        isFalse,
      );
      expect(
        ShelfView.decode(settings.shelfView).show(ShelfDisplay.language),
        isFalse,
      );
      await tap('Apply');
      final saved = ShelfView.decode(settings.shelfView);
      expect(saved.filters, {
        ShelfRule.unread: true,
        ShelfRule.downloaded: false,
      });
      expect(saved.order, ShelfOrder.total);
      expect(saved.ascending, isFalse);
      expect(saved.show(ShelfDisplay.read), isFalse);
      expect(saved.show(ShelfDisplay.unread), isTrue);
      expect(saved.show(ShelfDisplay.local), isTrue);
      expect(saved.show(ShelfDisplay.language), isTrue);
      await tap('Options');
      await tap('Reset');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(settings.shelfView, saved.encode());

      await tap('Options');
      await tap('Reset');
      await tap('Apply');
      expect(settings.shelfView, ShelfView(category: 42).encode());

      final smart = ShelfView(category: SmartCategory.unread.id)
          .toggleDisplay(ShelfDisplay.smartCategories);
      await settings.update(shelfView: smart.encode());
      await tap('Options');
      await tap('Reset');
      await tap('Apply');
      expect(settings.shelfView, ShelfView().encode());
    },
  );
}
