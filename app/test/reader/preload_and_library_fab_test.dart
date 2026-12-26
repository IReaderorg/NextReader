import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CountingLibrary extends PreviewLibrary {
  _CountingLibrary() : super(empty: true);
  final readCounts = <int, int>{};

  @override
  Future<Chapter> read(int bookId, int index) async {
    readCounts[index] = (readCounts[index] ?? 0) + 1;
    return super.read(bookId, index);
  }
}

void main() {
  testWidgets(
    'ReaderPage preloading defaults off and caches next offline chapter once when enabled',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      Future<void> waitForPreload() async {
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
      }

      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.continuous, transitions: false),
      );
      expect(settings.preloadNextChapter, isFalse);

      // Default off: opening chapter 0 does NOT preload chapter 1.
      final defaultLibrary = _CountingLibrary();
      final defaultBook = await defaultLibrary.saveBook('Ember', 'Ada', [
        (title: 'One', text: 'Alpha.'),
        (title: 'Two', text: 'Beta.'),
      ]);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: ReaderPage(
              key: const ValueKey('default'),
              book: defaultBook,
              library: defaultLibrary,
              chapters: await defaultLibrary.contents(defaultBook.id),
              start: 0,
              settings: settings,
            ),
          ),
        ),
      );
      await waitForPreload();
      expect(defaultLibrary.readCounts[0], 1);
      expect(defaultLibrary.readCounts[1], isNull);

      // Opt in: enabling preloadNextChapter persists and caches chapter 1.
      await settings.update(preloadNextChapter: true);
      expect(ReadingPreferences(store).preloadNextChapter, isTrue);

      final library = _CountingLibrary();
      final book = await library.saveBook('Harbor', 'Ada', [
        (title: 'One', text: 'First chapter body.'),
        (title: 'Two', text: 'Second chapter body.'),
        (title: 'Three', text: 'Third chapter body.'),
      ]);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: ReaderPage(
              key: const ValueKey('enabled'),
              book: book,
              library: library,
              chapters: await library.contents(book.id),
              start: 0,
              settings: settings,
            ),
          ),
        ),
      );
      await waitForPreload();

      expect(library.readCounts[0], 1);
      expect(library.readCounts[1], 1); // preloaded!
      expect(library.readCounts[2], isNull);

      await tester.tap(find.byTooltip('Next chapter'));
      await waitForPreload();
      // Chapter 1 served from cache without a second read!
      expect(library.readCounts[1], 1);
      expect(library.readCounts[2], 1); // next chapter preloaded
    },
  );

  testWidgets(
    'Library floating resume button defaults off, opens resume book, and hides in incognito',
    (tester) async {
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Voyage', 'Ada', [
        (title: 'One', text: 'Text one.'),
        (title: 'Two', text: 'Text two.'),
      ]);
      await library.position(book.id, 1, 0.5);

      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      expect(settings.showLibraryFab, isFalse);

      (Book, int?)? opened;
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: LibraryShelf(
                library: library,
                settings: settings,
                open: (b, ch) async => opened = (b, ch),
                onImport: () {},
                onRefresh: () async {},
                onSources: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library-resume-fab')), findsNothing);

      await settings.update(showLibraryFab: true);
      await tester.pumpAndSettle();
      expect(ReadingPreferences(store).showLibraryFab, isTrue);

      final fab = find.byKey(const Key('library-resume-fab'));
      expect(fab, findsOneWidget);
      await tester.tap(fab);
      await tester.pumpAndSettle();
      expect(opened?.$1.id, book.id);
      expect(opened?.$2, 1);

      await settings.update(incognito: true);
      await tester.pumpAndSettle();
      expect(fab, findsNothing);
    },
  );

  testWidgets(
    'Library floating resume button renders cleanly on 320x680 Arabic RTL 2x',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Starlight', 'Ada', [
        (title: 'One', text: 'Body.'),
      ]);
      await library.position(book.id, 0, 0.25);

      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.update(showLibraryFab: true);

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: LibraryShelf(
                library: library,
                settings: settings,
                open: (b, ch) async {},
                onImport: () {},
                onRefresh: () async {},
                onSources: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('library-resume-fab')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
