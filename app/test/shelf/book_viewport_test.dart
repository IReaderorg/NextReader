import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/library/presentation/book_viewport.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'remote and stored books share lazy sizes, layout and a full-width footer',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final built = <int>{};
      var opened = -1;
      Future<void> mount({
        bool large = false,
        int count = 200,
        ShelfLayout layout = ShelfLayout.compact,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: MediaQueryData(
                  textScaler: TextScaler.linear(large ? 2 : 1),
                ),
                child: BookViewport(
                  layout: layout,
                  columns: 0,
                  controller: controller,
                  itemCount: count,
                  footer: const Text('End'),
                  itemBuilder: (context, index, actual) {
                    built.add(index);
                    return BookTile(
                      title: 'Title $index',
                      author: 'Author',
                      layout: actual,
                      cover: ColoredBox(
                        key: ValueKey(index),
                        color: Colors.blue,
                      ),
                      onTap: () => opened = index,
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount();
      expect(built.length, lessThan(40));
      final first = tester.getRect(find.byKey(const ValueKey(0)));
      final second = tester.getRect(find.byKey(const ValueKey(1)));
      expect(first.top, second.top);
      expect(first.width, 160);
      await tester.tap(find.text('Title 0'));
      expect(opened, 0);
      await mount(count: 2, layout: ShelfLayout.comfortable);
      expect(tester.getSize(find.text('End')).width, 360);
      await mount(count: 2, large: true);
      expect(
        tester.widget<BookTile>(find.byType(BookTile).first).layout,
        ShelfLayout.list,
      );
      expect(tester.getSize(find.byKey(const ValueKey(0))).width, 54);
      expect(tester.takeException(), isNull);
    },
  );
}
