import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_tile.dart';
import 'package:omnira/features/library/presentation/book_viewport.dart';
import 'package:omnira/features/library/presentation/shelf.dart';
import 'package:omnira/features/library/presentation/shelf_tile.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

void main() {
  Future<void> scrollShelf(WidgetTester tester, int columns) async {
    tester.view.physicalSize = Size(columns == 3 ? 411 : 360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = ReadingPreferences(null);
    if (columns == 2) await settings.update(columns: 2);
    final photo = 7 * columns;
    addTearDown(settings.dispose);
    final library = PreviewLibrary.fromBooks([
      for (var id = 1; id <= 20 * columns; id++)
        Book(
          id: id,
          title: 'Book ${100 + id}',
          author: 'A',
          count: 25,
          hasCover: id == photo,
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
    // The resume header and the grid can both show the same book.
    Finder gridTile(int id) => find.byWidgetPredicate(
      (widget) => widget is ShelfTile && widget.key == ValueKey(id),
      skipOffstage: false,
    );
    final first = gridTile(1);
    final position = Scrollable.of(tester.element(first)).position;
    final start = tester.getRect(first);
    final stride = start.height + Space.shelfRow;
    final viewport = tester.getRect(find.byType(BookViewport));
    Set<int> mounted() => tester
        .widgetList<ShelfTile>(find.byType(ShelfTile, skipOffstage: false))
        .map((tile) => tile.book.id)
        .toSet();
    void checkVisible() {
      for (var row = 0; row < 20; row++) {
        final top = start.top + row * stride - position.pixels;
        if (top > viewport.bottom + Space.shelfRow ||
            top + start.height < viewport.top - Space.shelfRow) {
          continue;
        }
        for (var column = 0; column < columns; column++) {
          final item = row * columns + column + 1;
          final tile = gridTile(item);
          expect(tester.getTopLeft(tile).dy, closeTo(top, .001));
        }
      }
    }

    var previous = mounted();
    var sawPhoto = false;
    Future<void> frames(int count, {bool start = false}) async {
      final step = start ? Duration.zero : const Duration(milliseconds: 16);
      for (var i = 0; i < count; i++) {
        await tester.pump(step);
        final current = mounted();
        final added = current.difference(previous);
        if (added.contains(photo - columns + 1)) {
          // A stored cover must start loading as soon as its row arrives.
          expect(added, contains(photo));
          sawPhoto = true;
        }
        added.remove(photo);
        expect(added.length, lessThanOrEqualTo(1), reason: 'Mounted $added');
        previous = current;
        checkVisible();
      }
    }

    final forward = position.animateTo(
      columns == 2 ? 2400 : 2560,
      duration: const Duration(milliseconds: 800),
      curve: Curves.linear,
    );
    await frames(1, start: true);
    await frames(31);
    final back = position.animateTo(
      0,
      duration: Duration(milliseconds: columns == 2 ? 480 : 496),
      curve: Curves.linear,
    );
    await forward;
    await frames(1, start: true);
    await frames(columns == 2 ? 31 : 32);
    await back;
    expect(sawPhoto, isTrue);
    if (columns == 3) {
      // Jump into the cache on the very first frame of a new row. Its
      // third card must be tappable before its second deferred frame.
      final moving = position.animateTo(
        1280,
        duration: const Duration(milliseconds: 400),
        curve: Curves.linear,
      );
      await frames(1, start: true);
      for (var i = 0; i < 20 && !previous.contains(16); i++) {
        await frames(1);
      }
      expect(previous, contains(16));
      expect(previous, isNot(contains(18)));
      position.jumpTo(5 * stride);
      await moving;
      await tester.pump();
      checkVisible();
      await tester.tap(gridTile(18).hitTestable());
      expect(opened, 18);
    }

    position.jumpTo(15 * stride);
    await tester.pump();
    checkVisible();
    final target = 15 * columns + 1;
    await tester.tap(gridTile(target).hitTestable());
    expect(opened, target);
  }

  testWidgets(
    'scrolling splits offscreen work without delaying artwork',
    (tester) => scrollShelf(tester, 2),
  );

  testWidgets(
    'three columns stagger cached cards and reveal a deferred row on a jump',
    (tester) => scrollShelf(tester, 3),
  );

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
