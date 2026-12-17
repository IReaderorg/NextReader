import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

void main() {
  Future<({PreviewLibrary library, ReadingPreferences settings})> open(
    WidgetTester tester, {
    bool paged = true,
    bool volume = false,
    double scale = 1,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final library = PreviewLibrary(empty: true);
    final book = await library.saveBook('Test book', 'Author', [
      (
        title: 'Dawn',
        text: '${'River light on the water.\n' * 88}Last sentence.',
      ),
      (title: 'Noon', text: 'A short chapter.'),
    ]);
    final rows = await library.contents(book.id);
    final settings = ReadingPreferences(null);
    await settings.saveReaderOptions(
      ReaderOptions(
        mode: paged ? ReadingMode.paged : ReadingMode.continuous,
        transitions: false,
        volumeKeys: volume,
      ),
    );
    await tester.pumpWidget(
      ReadingScope(
        preferences: settings,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: ReaderPage(
            book: book,
            library: library,
            chapters: rows,
            start: 0,
            settings: settings,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (library: library, settings: settings);
  }

  testWidgets(
    'page taps, keyboard, progress, chapter picker and mode switching live on one route',
    (tester) async {
      final state = await open(tester);
      expect(find.byType(PagedChapter), findsOneWidget);
      expect(find.byType(ReaderNavigationBar), findsOneWidget);
      PageController pages() =>
          tester.widget<PageView>(find.byType(PageView)).controller!;
      expect(pages().page, 0);
      final bounds = tester.getRect(find.byType(PagedChapter));
      await tester.tapAt(bounds.centerRight - const Offset(16, 0));
      await tester.pumpAndSettle();
      expect(pages().page, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(pages().page, 2);
      await tester.pump(const Duration(milliseconds: 480));
      expect((await state.library.books()).single.progress, greaterThan(0));
      await tester.tapAt(bounds.center);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderNavigationBar), findsNothing);
      await tester.tapAt(tester.getCenter(find.byType(PagedChapter)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reader-chapters')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Noon'));
      await tester.pumpAndSettle();
      expect(tester.widget<NotebookBody>(find.byType(NotebookBody)).index, 1);
      await tester.tap(find.byTooltip('Reading preferences'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Scroll Mode'),
        160,
        scrollable: find
            .descendant(
              of: find.byType(PreferencesSheet),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.text('Scroll Mode'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(state.settings.readerOptions.mode, ReadingMode.continuous);
      expect(find.byType(PagedChapter), findsNothing);
      expect(find.textContaining('A short chapter.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'volume controls are released on overlays and use the same page action as keys',
    (tester) async {
      const channel = MethodChannel('dev.nextreader.app/display');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final enabled = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'volumeNavigation') {
          enabled.add(call.arguments as bool);
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await open(tester, volume: true, scale: 1.45);
      expect(enabled, [true]);
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('volumeKey', 'down')),
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        1,
      );
      await tester.tap(find.byTooltip('Reader actions'));
      await tester.pumpAndSettle();
      expect(enabled.last, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(enabled.last, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(enabled.last, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'continuous keyboard movement, chapter seeking and incognito preserve the previous history',
    (tester) async {
      final state = await open(tester, paged: false);
      await state.settings.update(incognito: true);
      final before = (await state.library.books()).single;
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(
        find.byKey(const Key('reader-progress')),
      );
      expect(slider.value, greaterThan(0));
      slider.onChanged!(.6);
      slider.onChangeEnd!(.6);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect((await state.library.books()).single.progress, before.progress);
      expect(tester.takeException(), isNull);
    },
  );
}
