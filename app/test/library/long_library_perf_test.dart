import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/presentation/book_cover.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/library/presentation/shelf_pages.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../../performance_test/libraries.dart';
import '../../performance_test/metrics_test.dart' as sampling;
import '../../performance_test/render_probe.dart' show ProbeViewport;

// Wall-clock samples for these same workloads belong to render_probe.dart.
void main() {
  test('render statistics, frame attribution and input bounds', sampling.main);

  testWidgets(
    'a repeated metrics notification leaves the same viewport valid',
    (tester) async {
      final view = tester.view;
      addTearDown(view.reset);
      final initial = ProbeViewport.capture(view);
      tester.binding.handleMetricsChanged();
      await tester.pump();
      expect(initial.matches(view), isTrue);
      view.physicalSize = view.physicalSize + const Offset(12, 0);
      await tester.pump();
      expect(initial.matches(view), isFalse);
      view.resetPhysicalSize();
      view.devicePixelRatio *= 1.5;
      await tester.pump();
      expect(initial.matches(view), isFalse);
    },
  );

  test(
    'shelf query filters and orders the complete 1,000-book preview',
    () async {
      final result = await search(searchFixture());
      expect(result.libraryCount, 1000);
      expect(result.ids, [509, 507, 505, 503, 501, 51]);
      expect(result.items.map((book) => book.id), result.ids);
    },
  );

  testWidgets(
    'a 10,000-book shelf pages only visible ranges and invalidates a removed book',
    (tester) async {
      final library = RenderShelf(10000);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);

      Future<void> render(int revision) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: LibraryShelf(
                library: library,
                revision: revision,
                settings: settings,
                open: (_, _) async {},
                onImport: () {},
                onRefresh: () async {},
                onSources: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final tiles = find.byType(ShelfTile);
      Iterable<int> visible() =>
          tester.widgetList<ShelfTile>(tiles).map((w) => w.book.id);
      void checkFrames() {
        final covers = find.descendant(
          of: tiles,
          matching: find.byType(MissingBookCover),
        );
        expect(covers, findsNWidgets(visible().length));
        for (final cover in tester.elementList(covers)) {
          var clips = 0, layouts = 0;
          cover.visitAncestorElements((element) {
            final part = element.widget;
            if (part is ClipRRect || part is ClipPath) clips++;
            if (part is LayoutBuilder) layouts++;
            return part is! ShelfTile;
          });
          expect(clips, 1, reason: 'One rounded cover frame per tile');
          expect(layouts, lessThanOrEqualTo(1));
        }
      }

      await render(0);
      expect(find.text('Volume 0000'), findsOneWidget);
      checkFrames();
      expect(library.queries, 1);
      expect(library.pages, 0);
      expect(visible().length, lessThan(ShelfPages.size));
      final position = Scrollable.of(tester.element(tiles.first)).position;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(visible(), contains(10000));
      expect(visible(), isNot(contains(1)));
      checkFrames();
      expect(library.queries, 1);
      expect(library.pages, inInclusiveRange(1, 2));
      expect(library.largestFetch, lessThanOrEqualTo(ShelfPages.size));

      await library.remove(10000);
      await render(1);
      expect(library.queries, 2);
      expect(library.lastCount, 9999);
      final current = Scrollable.of(tester.element(tiles.first)).position;
      current.jumpTo(current.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(visible(), contains(9999));
      expect(visible(), isNot(contains(10000)));
      checkFrames();
      expect(library.largestFetch, lessThanOrEqualTo(ShelfPages.size));
      expect(tester.takeException(), isNull);
    },
  );
}
