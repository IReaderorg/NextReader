import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import 'stream_checks.dart' show checkStream;
import 'reader_controls.dart';

class _Local extends PreviewLibrary {
  _Local() : super(empty: true);
  final reads = <int>[];
  final writes = <(int, double)>[];
  @override
  Future<Chapter> read(int id, int chapter) async {
    reads.add(chapter);
    return super.read(id, chapter);
  }

  @override
  Future<void> position(int id, int chapter, double progress) async {
    writes.add((chapter, progress));
    await super.position(id, chapter, progress);
  }
}

void main() {
  test(
    'chapter batches stay contiguous and cancellable with bounded retained text',
    checkStream,
  );
  Future<(_Local, ReadingPreferences, Book)> open(
    WidgetTester tester, {
    int? gap,
    bool incognito = false,
    double resume = 0,
    bool narrow = false,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final library = _Local();
    var book = await library.saveBook('Night journal', 'Test author', [
      for (int i = 0; i < 14; i++)
        (title: 'Part $i', text: 'A line $i.\n' * 72 + 'End $i.'),
    ]);
    if (resume > 0) {
      await library.position(book.id, 0, resume);
      book = (await library.books()).single;
      library.writes.clear();
    }
    final rows = await library.contents(book.id);
    final settings = ReadingPreferences(null);
    await settings.update(incognito: incognito, preloadNextChapter: true);
    await settings.saveReaderOptions(
      const ReaderOptions(mode: ReadingMode.infinite, transitions: false),
    );
    await tester.pumpWidget(
      ReadingScope(
        preferences: settings,
        child: MaterialApp(
          theme: narrow ? ThemeData.dark() : null,
          builder: narrow
              ? (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(1.6)),
                  child: Directionality(
                    textDirection: TextDirection.rtl,
                    child: child!,
                  ),
                )
              : null,
          home: ReaderPage(
            book: book,
            library: library,
            start: 0,
            settings: settings,
            chapters: [
              for (final (i, row) in rows.indexed)
                (
                  title: row.title,
                  bookmarked: false,
                  wasRead: false,
                  available: i != gap,
                  addedAt: 0,
                  uploadedAtMs: null,
                ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (library, settings, book);
  }

  ScrollController scroll(WidgetTester tester) => tester
      .widget<CustomScrollView>(
        find
            .descendant(
              of: find.byKey(const Key('reader-infinite')),
              matching: find.byType(CustomScrollView),
            )
            .first,
      )
      .controller!;
  int active(WidgetTester tester) => tester
      .widget<ReaderNavigationBar>(find.byType(ReaderNavigationBar))
      .index;
  double height(WidgetTester tester, int index) =>
      tester.getSize(find.byKey(ValueKey('reader-stream-$index'))).height;

  testWidgets(
    'restoring and scrubbing use the current chapter rather than the full list',
    (tester) async {
      final (library, settings, _) = await open(tester, resume: .63);
      final controller = scroll(tester);
      final first = height(tester, 0);
      expect(controller.offset / first, closeTo(.63, .02));
      controller.jumpTo(1.4 * first);
      await tester.pumpAndSettle();
      expect(active(tester), 1);
      final slider = await readerProgressSlider(tester);
      slider.onChangeStart!(slider.value);
      slider.onChangeEnd!(.72);
      await tester.pumpAndSettle();
      expect(controller.offset / first, closeTo(1.72, .03));
      await settings.update(size: 36);
      await tester.pumpAndSettle();
      expect(active(tester), 1);
      expect(currentReaderProgress(tester), closeTo(.72, .03));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(library.writes.last.$1, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the last loaded footer finishes a book of short chapters in one action',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(420, 1220));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final library = _Local();
      final book = await library.saveBook('Short book', 'Writer', [
        (title: 'One', text: 'First sentence.'),
        (title: 'Two', text: 'Second sentence.'),
      ]);
      final settings = ReadingPreferences(null);
      await settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.infinite),
      );
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => openChapter(
                    context,
                    book: book,
                    library: library,
                    settings: settings,
                    index: 0,
                  ),
                  child: const Text('Read'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();
      expect(scroll(tester).position.maxScrollExtent, 0);
      expect(active(tester), 0);
      expect(library.reads, [0, 1]);
      await tester.tap(find.text('Finish book'));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsNothing);
      expect(library.writes.last, (1, 1.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'lazy sections reload on a backward seek past the retained window',
    (tester) async {
      final (library, _, _) = await open(tester);
      final controller = scroll(tester);
      final first = height(tester, 0);
      for (int i = 1; i < 10; i++) {
        controller.jumpTo(first * (i + .81));
        await tester.pumpAndSettle();
        expect(active(tester), i);
      }
      expect(library.reads.length, greaterThan(10));
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect(active(tester), 0);
      expect(library.reads.where((index) => index == 0), hasLength(2));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an auto scroll step never races ahead of the next local chapter',
    (tester) async {
      final (library, settings, _) = await open(tester);
      final first = height(tester, 0);
      final controller = scroll(tester);
      controller.jumpTo(first * 2.82);
      await tester.pumpAndSettle();
      controller.jumpTo(first * .08);
      await tester.pumpAndSettle();
      expect(active(tester), 0);
      library.writes.clear();
      final ratio = MediaQuery.devicePixelRatioOf(
        tester.element(find.byType(ReaderPage)),
      );
      final step = settings.readerOptions.scrollDuration(
        height(tester, 0) / 4,
        ratio,
      );
      final labels = tester.element(find.byType(ReaderNavigationBar)).l10n;
      tester.semantics.tap(find.semantics.byLabel(labels.autoScroll));
      await tester.pump();
      for (int i = 0; i < 10; i++) {
        await tester.pump(step);
      }
      await tester.pumpAndSettle();
      expect(active(tester), 1);
      expect(find.byKey(const Key('reader-stop-scroll')), findsNothing);
      expect(library.writes.any((entry) => entry.$1 > 1), isFalse);
      expect(library.reads.where((id) => id == 1), hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a narrow RTL viewport uses one active position counter and honors large text',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 690));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final (library, settings, _) = await open(tester, narrow: true);
      await settings.update(showCurrentTime: true);
      await tester.pumpAndSettle();
      final controller = scroll(tester);
      final first = height(tester, 0);
      controller.jumpTo(first - 120);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-position')), findsOneWidget);
      expect(active(tester), 0);
      controller.jumpTo(first + 44);
      await tester.pumpAndSettle();
      expect(active(tester), 1);
      expect(find.byKey(const Key('reader-position')), findsOneWidget);
      expect(library.reads, [0, 1, 2]);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'only visible chapters receive progress, marks and a mode switch',
    (tester) async {
      final (library, settings, book) = await open(tester);
      expect(library.reads, [0, 1, 2]);
      expect(active(tester), 0);
      expect(library.writes.every((event) => event.$1 == 0), isTrue);
      final controller = scroll(tester);
      final first = height(tester, 0);
      controller.jumpTo(first * 1.25);
      await tester.pumpAndSettle();
      expect(active(tester), 1);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      expect(library.writes, contains((0, 1.0)));
      expect(library.writes.last.$1, 1);
      expect(library.writes.last.$2, closeTo(.25, .04));
      await tester.tap(find.byTooltip('Bookmark chapter'));
      await tester.pumpAndSettle();
      final rows = await library.contents(book.id);
      expect(rows[0].bookmarked, isFalse);
      expect(rows[1].bookmarked, isTrue);
      controller.jumpTo(first * .8);
      await tester.pumpAndSettle();
      expect(active(tester), 0);
      controller.jumpTo(first * 1.3);
      await tester.pumpAndSettle();
      await settings.saveReaderOptions(
        settings.readerOptions.copyWith(mode: ReadingMode.paged),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<NotebookBody>(find.byType(NotebookBody)).index, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'stream boundaries do not skip a missing chapter or persist incognito reads',
    (tester) async {
      final (library, _, _) = await open(tester, gap: 2, incognito: true);
      final controller = scroll(tester);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(library.reads, [0, 1]);
      expect(active(tester), 1);
      final labels = tester.element(find.byType(ReaderPage)).l10n;
      expect(find.text(labels.readingFlowChapterMissing(3)), findsOneWidget);
      expect(find.text('Next chapter'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(library.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
