import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/library/presentation/book_viewport.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets('scrolling splits offscreen work without delaying artwork', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = ReadingPreferences(null);
    await settings.update(columns: 2);
    addTearDown(settings.dispose);
    final library = PreviewLibrary.fromBooks([
      for (var id = 1; id <= 40; id++)
        Book(
          id: id,
          title: 'Book ${100 + id}',
          author: 'A',
          count: 25,
          hasCover: id == 14,
        ),
    ]);
    var opened = -1;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: LibraryShelf(
            library: library,
            settings: settings,
            open: (book, _) async => opened = book.id,
            onImport: () {},
            onRefresh: () async {},
            onSources: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey(1));
    final position = Scrollable.of(tester.element(first)).position;
    final start = tester.getRect(first);
    final stride = start.height + Space.shelfRow;
    final viewport = tester.getRect(find.byType(BookViewport));
    Set<int> mounted() => tester
        .widgetList<ShelfTile>(find.byType(ShelfTile, skipOffstage: false))
        .map((tile) => tile.book.id)
        .toSet();
    void checkVisible() {
      for (var id = 1; id < 40; id += 2) {
        final top = start.top + (id ~/ 2) * stride - position.pixels;
        if (top >= viewport.bottom || top + start.height <= viewport.top) {
          continue;
        }
        for (final item in [id, id + 1]) {
          final tile = find.byKey(ValueKey(item));
          expect(tester.getTopLeft(tile).dy, closeTo(top, .001));
        }
      }
    }

    var previous = mounted();
    var sawPhoto = false;
    Future<void> frames(int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final current = mounted();
        final added = current.difference(previous);
        if (added.contains(13)) {
          // A stored cover must start loading as soon as its row arrives.
          expect(added, contains(14));
          sawPhoto = true;
        } else {
          expect(added.length, lessThanOrEqualTo(1));
        }
        previous = current;
        checkVisible();
      }
    }

    final forward = position.animateTo(
      2400,
      duration: const Duration(milliseconds: 800),
      curve: Curves.linear,
    );
    await tester.pump();
    await frames(31);
    final back = position.animateTo(
      0,
      duration: const Duration(milliseconds: 480),
      curve: Curves.linear,
    );
    await forward;
    await tester.pump();
    await frames(31);
    await back;
    expect(sawPhoto, isTrue);
    // The target is the first tile in the sixteenth two-column row.
    position.jumpTo(15 * stride);
    await tester.pump();
    checkVisible();
    await tester.tap(find.byKey(const ValueKey(31)).hitTestable());
    expect(opened, 31);
  });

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
      expect(first.width, 168);
      expect(first.height, first.width * 1.5);
      expect(second.left - first.right, 4);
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
