import 'dart:async';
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

  final requested = <int>[];
  int get reads => requested.length;

  @override
  Future<Uint8List?> cover(int id) async {
    requested.add(id);
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
  }
}

class _FlingPhysics extends ScrollPhysics {
  const _FlingPhysics(this.flinging, {super.parent});
  final bool Function() flinging;

  @override
  _FlingPhysics applyTo(ScrollPhysics? ancestor) =>
      _FlingPhysics(flinging, parent: buildParent(ancestor));

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) => flinging();
}

void main() {
  testWidgets('a fling reads only the stored covers still on screen', (
    tester,
  ) async {
    final library = _Covers();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    void startScroll() {
      unawaited(
        scroll.animateTo(
          scroll.offset == 0 ? 64 : 0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.linear,
        ),
      );
      expect(scroll.position.isScrollingNotifier.value, isTrue);
    }

    Future<void> mount(
      int? id, {
      bool active = true,
      bool accessible = false,
    }) => tester.pumpWidget(
      MaterialApp(
        home: SingleChildScrollView(
          controller: scroll,
          padding: const EdgeInsets.only(bottom: 600),
          physics: _FlingPhysics(
            () => scroll.position.isScrollingNotifier.value,
          ),
          child: TickerMode(
            enabled: active,
            child: MediaQuery(
              data: MediaQueryData(accessibleNavigation: accessible),
              child: SizedBox(
                height: 190,
                child: id == null
                    ? null
                    : BookCover.inTile(
                        book: Book(
                          id: id,
                          title: 'Book $id',
                          author: 'A',
                          count: 25,
                          hasCover: true,
                        ),
                        library: library,
                      ),
              ),
            ),
          ),
        ),
      ),
    );

    await mount(null);
    startScroll();
    await mount(1);
    await tester.pump();
    expect(find.byType(MissingBookCover), findsOneWidget);
    expect(library.requested, isEmpty);
    await mount(null);
    await tester.pumpAndSettle();
    expect(library.requested, isEmpty);

    startScroll();
    await mount(2);
    await mount(3);
    expect(library.requested, isEmpty);
    await tester.pumpAndSettle();
    expect(library.requested, [3]);
    expect(find.byType(CoveredArt), findsOneWidget);

    startScroll();
    await mount(3);
    expect(find.byType(CoveredArt), findsOneWidget);
    await mount(4);
    await mount(4, active: false);
    await tester.pumpAndSettle();
    expect(library.requested, [3]);
    await mount(4);
    await tester.pumpAndSettle();
    expect(library.requested, [3, 4]);

    startScroll();
    await mount(5, accessible: true);
    expect(library.requested, [3, 4, 5]);
    await tester.pumpAndSettle();
  });

  testWidgets('a pinned archived book exposes both shelf indicators', (
    tester,
  ) async {
    final library = _Covers();
    for (final layout in [ShelfLayout.list, ShelfLayout.compact]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: Center(
              child: SizedBox(
                width: layout == ShelfLayout.list ? 340 : 140,
                height: 300,
                child: ShelfTile(
                  book: const Book(
                    id: 1,
                    title: 'Book',
                    author: 'A',
                    count: 25,
                    archived: true,
                    pinned: true,
                  ),
                  library: library,
                  layout: layout,
                  open: () {},
                  resume: () {},
                  onLongPress: () {},
                ),
              ),
            ),
          ),
        ),
      );
      final labels = tester.element(find.byType(ShelfTile)).l10n;
      expect(
        tester.widget<Icon>(find.byIcon(Icons.push_pin)).semanticLabel,
        labels.organizePinned,
      );
      if (layout == ShelfLayout.list) {
        expect(find.text(labels.organizeArchived), findsOneWidget);
      } else {
        expect(
          tester.widget<Icon>(find.byIcon(Icons.archive_rounded)).semanticLabel,
          labels.organizeArchived,
        );
      }
    }
  });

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
      expect(art.height, closeTo(value * Space.compactCoverRatio, 1e-8));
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
                    height: width * Space.compactCoverRatio,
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
    'a narrow list pane places its badge row below the artwork on a wide screen',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                child: BookTile(
                  title: 'Tide',
                  author: 'Iris',
                  layout: ShelfLayout.list,
                  cover: const MissingBookCover(seed: 7),
                  badges: const Text('12'),
                  trailing: const SizedBox.square(dimension: Space.target),
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      final art = tester.getRect(find.byType(MissingBookCover));
      final badge = tester.getRect(find.text('12'));
      expect(badge.top, greaterThan(art.bottom));
      expect(badge.left, art.left);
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

  testWidgets(
    'optional provenance badges use shelf metadata and keep resume reachable',
    (tester) async {
      final library = _Covers();
      const local = Book(
        id: 1,
        title: 'قمر',
        author: 'A',
        count: 8,
        unread: 2,
        downloaded: 0,
        isLocal: true,
      );
      const linked = Book(
        id: 2,
        title: 'نور',
        author: 'B',
        count: 8,
        unread: 2,
        downloaded: 8,
        sourceId: 'private.provider',
        sourceLanguage: 'EN',
      );
      final defaults = ShelfView();
      final both = defaults
          .toggleDisplay(ShelfDisplay.local)
          .toggleDisplay(ShelfDisplay.language);
      var resumed = 0;
      Future<AppStrings> mount(
        Book book,
        ShelfLayout layout,
        ShelfView view,
      ) async {
        final list = layout == ShelfLayout.list;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            theme: ReaderDesign.theme(Palette.night, Brightness.dark),
            home: Scaffold(
              body: Center(
                child: MediaQuery(
                  data: MediaQueryData(
                    textScaler: TextScaler.linear(list ? 2 : 1),
                  ),
                  child: SizedBox(
                    width: list ? 320 : 140,
                    height: 300,
                    child: ShelfTile(
                      book: book,
                      library: library,
                      layout: layout,
                      view: view,
                      open: () => fail('The resume button must own its tap'),
                      resume: () => resumed++,
                      onLongPress: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(ShelfTile));
        expect(Directionality.of(context), TextDirection.rtl);
        return context.l10n;
      }

      final labels = await mount(local, ShelfLayout.compact, defaults);
      final localBadge = find.byWidgetPredicate(
        (widget) =>
            (widget is Text && widget.data == labels.bookLocal) ||
            (widget is Icon && widget.icon == Icons.folder_rounded),
      );
      final language = find.text('EN');
      final resume = find.byTooltip(labels.shelfOpenLast);
      expect(localBadge, findsNothing);
      await mount(linked, ShelfLayout.compact, defaults);
      expect(language, findsNothing);
      await mount(
        local,
        ShelfLayout.compact,
        defaults.toggleDisplay(ShelfDisplay.language),
      );
      expect(localBadge, findsNothing);
      await mount(
        linked,
        ShelfLayout.compact,
        defaults.toggleDisplay(ShelfDisplay.local),
      );
      expect(language, findsNothing);
      for (final layout in ShelfLayout.values) {
        await mount(local, layout, both);
        expect(localBadge, findsOneWidget);
        if (layout == ShelfLayout.list) {
          expect(find.text(labels.bookLocal), findsOneWidget);
        } else {
          expect(
            tester.widget<Icon>(localBadge).semanticLabel,
            labels.bookLocal,
          );
        }
        expect(
          tester.getRect(localBadge).overlaps(tester.getRect(resume)),
          isFalse,
        );
        expect(language, findsNothing);
        await mount(linked, layout, both);
        expect(localBadge, findsNothing);
        expect(language, findsOneWidget);
        expect(find.text(linked.sourceId!), findsNothing);
        expect(
          tester.getSemantics(language).label,
          contains(labels.sourceReportLanguage('EN')),
        );
        expect(
          tester.getRect(language).overlaps(tester.getRect(resume)),
          isFalse,
        );
        await tester.tap(resume);
        expect(resumed, layout.index + 1);
      }
      const large = Book(
        id: 4,
        title: 'نور',
        author: 'B',
        count: 12345,
        downloaded: 0,
      );
      await mount(large, ShelfLayout.compact, defaults);
      final number = labels.formatNumber(large.count);
      expect(number, isNot('12345'));
      final badge = find.text(number);
      expect(badge, findsOneWidget);
      final spoken = labels.shelfBadge(labels.unread, number);
      expect(tester.getSemantics(badge).label, contains(spoken));
      await mount(large, ShelfLayout.list, defaults);
      expect(find.text(spoken), findsOneWidget);
      expect(find.text(number), findsNothing);

      await mount(
        const Book(id: 3, title: 'Unknown', author: '', count: 1),
        ShelfLayout.compact,
        both,
      );
      expect(localBadge, findsNothing);
      expect(language, findsNothing);
      expect(library.reads, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
