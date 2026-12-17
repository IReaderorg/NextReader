import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/presentation/book_options.dart';

void main() {
  testWidgets(
    'book and chapter options keep the same tri-state semantics, tabs and actions',
    (tester) async {
      bool? value;
      var applied = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, rebuild) => BookOptions(
                filters: [
                  BookFilterTile(
                    title: 'Unread',
                    state: value,
                    onTap: () => rebuild(() {
                      value = switch (value) {
                        null => true,
                        true => false,
                        false => null,
                      };
                    }),
                  ),
                ],
                sorting: [
                  BookChoiceTile(title: 'Title', selected: true, onTap: () {}),
                ],
                display: const [Text('Grid')],
                onReset: () => rebuild(() => value = null),
                applyLabel: 'Apply',
                onApply: () => applied = true,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Show all'), findsOneWidget);
      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(find.text('Show only'), findsOneWidget);
      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(find.text('Hide'), findsOneWidget);
      await tester.tap(find.text('Sort'));
      await tester.pumpAndSettle();
      expect(find.text('Title'), findsOneWidget);
      await tester.tap(find.text('Display'));
      await tester.pumpAndSettle();
      expect(find.text('Grid'), findsOneWidget);
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(value, isNull);
      await tester.tap(find.text('Apply'));
      expect(applied, isTrue);
    },
  );
}
