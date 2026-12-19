import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'caption keeps each name in its own direction and aligns to the shelf',
    (tester) async {
      for (final layout in TextDirection.values) {
        const title = '00 Island 014';
        const author = '14 نویسنده';
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: layout,
              child: const Material(
                child: BookCaption(title: title, author: author),
              ),
            ),
          ),
        );
        final label = tester.widget<Text>(find.text(title));
        final byline = tester.widget<Text>(find.text(author));
        expect(label.textDirection, TextDirection.ltr);
        expect(byline.textDirection, TextDirection.rtl);
        expect(
          label.textAlign,
          layout == TextDirection.rtl ? TextAlign.right : TextAlign.left,
        );
        expect(byline.textAlign, label.textAlign);
      }
    },
  );

  testWidgets(
    'list display toggles never mask the selected book and use real chapter counts',
    (tester) async {
      const book = Book(
        id: 1,
        title: 'Title',
        author: 'Author',
        count: 20,
        unread: 7,
        downloaded: 3,
      );
      Future<void> show(ShelfView view, {bool selected = false}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ShelfTile(
                book: book,
                library: PreviewLibrary(empty: true),
                layout: ShelfLayout.list,
                view: view,
                open: () {},
                resume: () {},
                onLongPress: () {},
                selected: selected,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final view = ShelfView();
      await show(view);
      expect(find.text('Read 13'), findsOneWidget);
      expect(find.text('Unread 7'), findsOneWidget);
      expect(find.text('Downloaded 3'), findsOneWidget);
      expect(find.byTooltip('Open last chapter'), findsOneWidget);
      await show(
        view
            .toggleDisplay(ShelfDisplay.unread)
            .toggleDisplay(ShelfDisplay.shortcut),
      );
      expect(find.text('Unread 7'), findsNothing);
      expect(find.byTooltip('Open last chapter'), findsNothing);
      await show(view, selected: true);
      expect(find.byTooltip('Open last chapter'), findsNothing);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    },
  );
}
