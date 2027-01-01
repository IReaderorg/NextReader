import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/activity_page.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_view.dart';
import 'package:omnira/features/preferences/presentation/preference_pages.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';

final Uint8List _samplePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

class _BookWithCover extends PreviewLibrary {
  _BookWithCover() : super(empty: true);
  int coverReads = 0;
  @override
  Future<Uint8List?> cover(int id) async {
    coverReads++;
    return _samplePng;
  }
}

class _ActivityFixture extends PreviewLibrary {
  _ActivityFixture(this.entries) : super(empty: true);
  final List<ChapterActivity> entries;
  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async => entries.skip(offset).take(limit).toList();
}

void main() {
  test('ChapterView sorts by extracted chapter number with unnumbered chapters last and round-trips encoding', () {
    const rows = <ChapterInfo>[
      (
        title: 'Prologue',
        bookmarked: false,
        available: true,
        wasRead: false,
        addedAt: 0,
        uploadedAtMs: null,
      ),
      (
        title: 'Chapter 10: Finale',
        bookmarked: false,
        available: true,
        wasRead: false,
        addedAt: 300,
        uploadedAtMs: null,
      ),
      (
        title: 'Chapter 2: Gate',
        bookmarked: false,
        available: true,
        wasRead: false,
        addedAt: 100,
        uploadedAtMs: null,
      ),
      (
        title: 'Ch. 3.5: Interlude',
        bookmarked: false,
        available: true,
        wasRead: false,
        addedAt: 200,
        uploadedAtMs: null,
      ),
      (
        title: 'Epilogue',
        bookmarked: false,
        available: true,
        wasRead: false,
        addedAt: 0,
        uploadedAtMs: null,
      ),
      (
        title: 'Episode 1: Dawn',
        bookmarked: false,
        available: true,
        wasRead: false,
        addedAt: 400,
        uploadedAtMs: null,
      ),
    ];

    const view = ChapterView(order: ChapterOrder.number);
    expect(view.prepare(rows), [5, 2, 3, 1, 0, 4]);
    // Unknown numbers and dates stay last in source order in either direction.
    expect(view.copyWith(descending: true).prepare(rows), [1, 3, 2, 5, 0, 4]);
    final restored = ChapterView.restore(view.encode());
    expect(restored.order, ChapterOrder.number);
    const fetchedView = ChapterView(order: ChapterOrder.fetched);
    expect(fetchedView.prepare(rows), [2, 3, 1, 5, 0, 4]);
    expect(fetchedView.copyWith(descending: true).prepare(rows), [
      5,
      1,
      3,
      2,
      0,
      4,
    ]);
    expect(
      ChapterView.restore(fetchedView.encode()).order,
      ChapterOrder.fetched,
    );
    expect(ChapterView.extractChapterNumber('Bonus #12.25'), 12.25);
    expect(ChapterView.extractChapterNumber('No digits here'), isNull);
  });

  testWidgets(
    'BookPage honors hideNovelBackdrop, novelInfoFab, Share clipboard copy, and Book Info dialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store);
      final library = _BookWithCover();
      final saved = await library.saveBook('Starlight Chronicle', 'Author A', [
        (title: 'Chapter 1', text: 'First page.'),
        (title: 'Chapter 2', text: 'Second page.'),
      ]);
      final book = Book(
        id: saved.id,
        title: saved.title,
        author: saved.author,
        count: saved.count,
        downloaded: saved.count,
        hasCover: true,
      );
      final downloads = createDownloads(library);
      addTearDown(downloads.dispose);

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: ReadingScope(
            preferences: prefs,
            child: MaterialApp(
              supportedLocales: AppStrings.supportedLocales,
              localizationsDelegates: AppStrings.delegates,
              home: BookPage(book: book, library: library, settings: prefs),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default: backdrop blur and floating read button are visible.
      expect(find.byType(ImageFiltered), findsOneWidget);
      final backdrop = tester.widget<Image>(
        find.descendant(
          of: find.byType(ImageFiltered),
          matching: find.byType(Image),
        ),
      );
      final image =
          (backdrop.image as ResizeImage).imageProvider as MemoryImage;
      expect(image.bytes, same(_samplePng));
      expect(library.coverReads, 1);
      expect(find.byType(FloatingActionButton), findsOneWidget);

      // Hide backdrop and switch to inline button.
      await prefs.update(hideNovelBackdrop: true, novelInfoFab: false);
      await tester.pumpAndSettle();
      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
      final start = find.ancestor(
        of: find.text('Start reading'),
        matching: find.bySubtype<FilledButton>(),
      );
      expect(start, findsOneWidget);
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);

      // Share previews bibliographic data and requires a separate Copy action.
      await tester.tap(find.byTooltip('Book actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(copied, isNull);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copied, contains('Starlight Chronicle'));
      expect(copied, contains('Author A'));

      // Book Info opens metadata dialog.
      await tester.tap(find.byTooltip('Book actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book Info'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Author: Author A'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'RelativeTimeMode changes ActivityPage labels and Appearance persists Novel Info controls in Arabic RTL 2x',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store);
      final now = DateTime.now();
      final threeDaysAgo = DateTime(now.year, now.month, now.day - 3, 12);
      final stamp = threeDaysAgo.millisecondsSinceEpoch / 1000;
      final library = _ActivityFixture([]);
      final book = await library.saveBook('Harbor', 'B', [
        (title: 'Ch 1', text: 'text'),
      ]);
      library.entries.add((
        bookId: book.id,
        index: 0,
        title: 'Ch 1',
        time: stamp,
        available: true,
        wasRead: false,
      ));

      await tester.pumpWidget(
        ReadingScope(
          preferences: prefs,
          child: MaterialApp(
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: Scaffold(
              body: ActivityPage(
                history: false,
                library: library,
                books: [book],
                open: (_, _) async {},
                onChanged: () {},
                onRefresh: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final formatted = MaterialLocalizations.of(
        tester.element(find.byType(ActivityPage)),
      ).formatMediumDate(threeDaysAgo);
      expect(find.text(formatted), findsOneWidget);

      await prefs.update(relativeTime: RelativeTimeMode.long);
      await tester.pumpAndSettle();
      expect(find.text('3 days ago'), findsOneWidget);

      await prefs.update(relativeTime: RelativeTimeMode.off);
      await tester.pumpAndSettle();
      expect(find.text(formatted), findsOneWidget);

      // Appearance settings page renders cleanly at 320 dp Arabic RTL 2x scale.
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        localizedFeature(
          ReadingScope(
            preferences: prefs,
            child: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showAppearancePreferences(context, prefs),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
          language: 'ar',
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(ListView)).l10n;
      await tester.scrollUntilVisible(
        find.text(s.optionsHideBackdrop),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(s.optionsHideBackdrop), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'BookPage transparent DetailAppBar aligns cleanly with status bar and responds to wide-card scroll',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 520);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final prefs = ReadingPreferences(store);
      addTearDown(prefs.dispose);
      final library = _BookWithCover();
      final saved = await library.saveBook(
        'Starlight Chronicle of the Distant Northern Reach',
        'Author A',
        [
          for (var i = 1; i <= 30; i++) (title: 'Chapter $i', text: 'Page $i.'),
        ],
      );
      final book = Book(
        id: saved.id,
        title: saved.title,
        author: saved.author,
        count: saved.count,
        downloaded: saved.count,
        hasCover: true,
      );
      final downloads = createDownloads(library);
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: ReadingScope(
            preferences: prefs,
            child: MediaQuery(
              data: const MediaQueryData(
                size: Size(1100, 520),
                padding: EdgeInsets.only(top: 32),
              ),
              child: MaterialApp(
                supportedLocales: AppStrings.supportedLocales,
                localizationsDelegates: AppStrings.delegates,
                home: BookPage(book: book, library: library, settings: prefs),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Backdrop uses ShaderMask dstIn dissolve so no bottom seam can appear.
      final mask = tester.widget<ShaderMask>(
        find.descendant(
          of: find.byType(DetailBackdropLayer),
          matching: find.byType(ShaderMask),
        ),
      );
      expect(mask.blendMode, BlendMode.dstIn);

      // DetailAppBar pins toolbarHeight to kToolbarHeight and transparent bar.
      final barAtRest = tester.widget<AppBar>(
        find.descendant(
          of: find.byType(DetailAppBar),
          matching: find.byType(AppBar),
        ),
      );
      expect(barAtRest.toolbarHeight, kToolbarHeight);
      expect(barAtRest.backgroundColor, Colors.transparent);
      expect(barAtRest.systemOverlayStyle?.statusBarColor, Colors.transparent);

      // Wide left card scroll drives DetailAppBar to become opaque.
      final detailsCardScroll = find.byType(SingleChildScrollView).first;
      await tester.drag(detailsCardScroll, const Offset(0, -180));
      await tester.pumpAndSettle();
      final barAfterScroll = tester.widget<AppBar>(
        find.descendant(
          of: find.byType(DetailAppBar),
          matching: find.byType(AppBar),
        ),
      );
      expect(barAfterScroll.backgroundColor, isNot(Colors.transparent));
      expect(tester.takeException(), isNull);
    },
  );
}
