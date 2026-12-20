import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/book_cover.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/features/security/presentation/covered_art.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

class _Covers extends PreviewLibrary {
  _Covers() : super(empty: true);

  int reads = 0;

  @override
  Future<Uint8List?> cover(int id) async {
    reads++;
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
  }
}

void main() {
  testWidgets('resizing a compact frame leaves its caption mounted unchanged', (
    tester,
  ) async {
    final width = ValueNotifier(140.0);
    addTearDown(width.dispose);
    final library = _Covers();
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Center(
            child: ValueListenableBuilder<double>(
              valueListenable: width,
              builder: (_, value, child) =>
                  SizedBox(width: value, height: 300, child: child),
              child: ShelfTile(
                book: const Book(id: 1, title: 'Book', author: 'A', count: 25),
                library: library,
                layout: ShelfLayout.compact,
                open: () {},
                resume: () {},
                onLongPress: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final caption = tester.widget<BookCaption>(find.byType(BookCaption));
    for (final value in [185.5, 144.0]) {
      width.value = value;
      await tester.pumpAndSettle();
      final art = tester.getSize(find.byType(MissingBookCover));
      expect(art.width, value);
      expect(art.height, closeTo(value * Space.coverRatio, 1e-8));
      expect(
        tester.widget<BookCaption>(find.byType(BookCaption)),
        same(caption),
      );
    }
    expect(library.reads, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing tile cover keeps no artwork request state', (
    tester,
  ) async {
    final library = _Covers();
    Future<void> show(bool stored) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: Center(
              child: SizedBox(
                width: 140,
                height: 200,
                child: BookCover.inTile(
                  book: Book(
                    id: 1,
                    title: 'Book',
                    author: 'A',
                    count: 25,
                    hasCover: stored,
                  ),
                  library: library,
                  missingLabel: const Text('Book'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(true);
    expect(find.byType(CoveredArt), findsOneWidget);
    await show(false);
    expect(find.text('Book'), findsOneWidget);
    expect(find.byType(CoveredArt), findsNothing);
    expect(find.byType(BookArtwork), findsNothing);
    await show(true);
    expect(find.byType(CoveredArt), findsOneWidget);
    expect(library.reads, 2);
  });

  testWidgets(
    'a framed photo keeps its size, decode limit and RTL E-Ink actions',
    (tester) async {
      final library = _Covers();
      final actions = <String>[];
      Future<void> show(double width) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            locale: const Locale('ar'),
            theme: ReaderDesign.theme(Palette.ink, Brightness.light),
            home: Scaffold(
              body: Center(
                child: MediaQuery(
                  data: const MediaQueryData(
                    devicePixelRatio: 1.75,
                    disableAnimations: true,
                  ),
                  child: SizedBox(
                    width: width,
                    height: width * Space.coverRatio,
                    child: ShelfTile(
                      book: const Book(
                        id: 1,
                        title: 'قمر',
                        author: 'A',
                        count: 7,
                        hasCover: true,
                      ),
                      library: library,
                      layout: ShelfLayout.compact,
                      open: () => actions.add('open'),
                      resume: () => actions.add('resume'),
                      onLongPress: () => actions.add('select'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final frame = find.ancestor(
          of: find.byType(CoveredArt),
          matching: find.byType(ClipRRect),
        );
        expect(tester.widget<ClipRRect>(frame).borderRadius, Space.book);
        expect(tester.getRect(find.byType(CoveredArt)), tester.getRect(frame));
        expect(
          find.descendant(
            of: find.byType(BookCover),
            matching: find.byType(ClipPath),
          ),
          findsNothing,
        );
        final image = tester.widget<Image>(find.byType(Image));
        expect((image.image as ResizeImage).width, (width * 1.75).ceil());
        expect(library.reads, 1);
      }

      await show(140);
      await show(168);
      const label = 'فتح الفصل الأخير';
      final resume = find.byTooltip(label);
      expect(tester.getSize(resume), const Size.square(Space.target));
      expect(
        tester.getSemantics(resume),
        isSemantics(
          tooltip: label,
          isButton: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      // A transparent shortcut should not paint a physical button shape
      // over every new cover in the scroll viewport.
      expect(
        find.descendant(
          of: find.byType(ShelfTile),
          matching: find.byType(PhysicalShape),
        ),
        findsNothing,
      );
      await tester.tap(find.byType(BookCover));
      await tester.tap(resume);
      await tester.longPress(find.byType(BookCover));
      await tester.pumpAndSettle();
      expect(actions, ['open', 'resume', 'select']);
    },
  );

  testWidgets('standalone artwork still owns a rounded cover frame', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: BookCover(
            book: const Book(id: 1, title: 'Title', author: '', count: 1),
            library: PreviewLibrary(empty: true),
            width: 140,
          ),
        ),
      ),
    );
    final fallback = find.byType(MissingBookCover);
    expect(tester.getSize(fallback), Size(140, 140 * Space.coverRatio));
    expect(
      find.descendant(
        of: find.byType(BookCover),
        matching: find.byType(ClipPath),
      ),
      findsOneWidget,
    );
  });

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
