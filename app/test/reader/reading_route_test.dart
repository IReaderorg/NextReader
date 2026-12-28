import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart'
    show SpeechSheet;
import 'package:nextreader/features/speech/speech_services.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../speech/speech_fixture.dart' show SpeechProfileFixture;
import 'reader_controls.dart';

void main() {
  Future<({PreviewLibrary library, ReadingPreferences settings})> open(
    WidgetTester tester, {
    bool paged = true,
    bool volume = false,
    bool nextAvailable = true,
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
            chapters: [
              rows.first,
              if (nextAvailable)
                rows.last
              else
                (
                  title: rows.last.title,
                  bookmarked: false,
                  available: false,
                  wasRead: false,
                  addedAt: 0,
                  uploadedAtMs: null,
                ),
            ],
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
    'one active clock and text weights follow the current reading mode',
    (tester) async {
      final state = await open(tester, paged: false);
      final clock = find.byKey(const Key('reader-session-clock'));
      final grip = find.byKey(const Key('reader-scroll-grip'));
      expect(clock, findsNothing);
      expect(grip, findsOneWidget);
      await state.settings.saveReaderOptions(
        state.settings.readerOptions.copyWith(
          bionic: true,
          showReadingTime: true,
          selectable: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(clock, findsOneWidget);
      final field = tester.widget<SelectableText>(
        find.byType(SelectableText).first,
      );
      expect(field.enableInteractiveSelection, isTrue);
      expect(
        field.textSpan!.children!
            .cast<TextSpan>()
            .firstWhere((span) => span.text!.trim().isNotEmpty)
            .style!
            .fontWeight,
        FontWeight.w600,
      );
      await state.settings.saveReaderOptions(
        state.settings.readerOptions.copyWith(mode: ReadingMode.paged),
      );
      await tester.pumpAndSettle();
      expect(clock, findsOneWidget);
      expect(grip, findsNothing);
      expect(find.byType(PagedChapter), findsOneWidget);
      await state.settings.saveReaderOptions(
        state.settings.readerOptions.copyWith(mode: ReadingMode.infinite),
      );
      await tester.pumpAndSettle();
      expect(clock, findsOneWidget);
      expect(grip, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'continuous reading applies linked vertical margins to both edges',
    (tester) async {
      final settings = (await open(tester, paged: false)).settings;
      Future<EdgeInsets> apply(ReaderOptions options) async {
        await settings.saveReaderOptions(options);
        await tester.pumpAndSettle();
        return tester
            .widget<SingleChildScrollView>(
              find.byKey(const Key('reader-scroll')),
            )
            .padding!
            .resolve(TextDirection.ltr);
      }

      final zero = await apply(
        settings.readerOptions.copyWith(verticalMargin: 0),
      );
      final linked = await apply(
        settings.readerOptions.copyWith(verticalMargin: 31),
      );
      expect(linked.top - zero.top, 31);
      expect(linked.bottom - zero.bottom, 31);
      final separate = await apply(
        settings.readerOptions.copyWith(bottomMargin: 7),
      );
      expect(separate.top, linked.top);
      expect(separate.bottom - zero.bottom, 7);
      expect(
        await apply(settings.readerOptions.copyWith(linkMargins: true)),
        linked,
      );
    },
  );

  testWidgets(
    'auto scroll is opt-in, advances at the chosen rate and releases on interaction',
    (tester) async {
      final state = await open(tester, paged: false);
      expect(state.settings.readerOptions.scrollSpeed, 1);
      ScrollController controller() => tester
          .widget<SingleChildScrollView>(find.byKey(const Key('reader-scroll')))
          .controller!;
      final ratio = MediaQuery.devicePixelRatioOf(
        tester.element(find.byType(ReaderPage)),
      );
      expect(controller().offset, 0);
      await tester.tap(
        find.descendant(
          of: find.byType(ReaderNavigationBar),
          matching: find.byIcon(Icons.speed_rounded),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(controller().offset, closeTo(20 / ratio, .3));
      await tester.tap(find.byKey(const Key('reader-faster')));
      await tester.pump();
      final initial = controller().offset;
      await tester.pump(const Duration(milliseconds: 320));
      expect(controller().offset - initial, closeTo(40 / ratio, .3));
      expect(state.settings.readerOptions.scrollSpeed, 2);
      await tester.tapAt(const Offset(130, 250));
      await tester.pumpAndSettle();
      final paused = controller().offset;
      await tester.pump(const Duration(seconds: 1));
      expect(controller().offset, paused);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'auto scroll pauses under menus and in background and advances one local chapter',
    (tester) async {
      await open(tester, paged: false);
      final trigger = find.descendant(
        of: find.byType(ReaderNavigationBar),
        matching: find.byIcon(Icons.speed_rounded),
      );
      final active = find.byKey(const Key('reader-stop-scroll'));
      Future<void> start() async {
        await tester.tap(trigger);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(active, findsOneWidget);
      }

      await start();
      await openReaderOverflow(tester);
      expect(active, findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(active, findsNothing);
      await start();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(active, findsNothing);
      await start();
      await tester.pump(const Duration(minutes: 10));
      await tester.pumpAndSettle();
      expect(active, findsNothing);
      expect(find.textContaining('A short chapter.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'auto scroll stops at a missing chapter without a source or network request',
    (tester) async {
      await open(tester, paged: false, nextAvailable: false);
      await tester.tap(
        find.descendant(
          of: find.byType(ReaderNavigationBar),
          matching: find.byIcon(Icons.speed_rounded),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(minutes: 10));
      await tester.pumpAndSettle();
      expect(tester.widget<NotebookBody>(find.byType(NotebookBody)).index, 0);
      expect(find.byKey(const Key('reader-stop-scroll')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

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
      await tester.tap(find.bySemanticsLabel('Reading preferences'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Scroll Mode'),
        160,
        scrollable: find
            .descendant(
              of: find.byType(PreferencesSheet),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first,
      );
      await tester.ensureVisible(find.text('Scroll Mode'));
      await tester.pumpAndSettle();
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
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      final bar = find.byType(ChapterFindBar);
      expect(bar, findsOneWidget);
      expect(enabled.last, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(enabled.last, isFalse);
      await tester.tap(
        find.descendant(of: bar, matching: find.byType(CloseButton)),
      );
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(enabled.last, isTrue);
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
      await openReaderOverflow(tester);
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
      await tester.pumpAndSettle();
      final before = (await state.library.books()).single;
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      final slider = await readerProgressSlider(tester);
      expect(slider.value, greaterThan(0));
      slider.onChangeStart!(slider.value);
      slider.onChanged!(.6);
      slider.onChangeEnd!(.6);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect((await state.library.books()).single.progress, before.progress);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the reader observes an active narration without starting it and ignores other chapters',
    (tester) async {
      final platform = _SpeechPlatform();
      final calls = platform.calls;
      final session = await open(tester, paged: false);
      expect(calls, isEmpty);
      final listener = speechRepository.changes.listen((_) {});
      addTearDown(() => unawaited(listener.cancel()));
      await tester.pumpAndSettle();
      expect(calls, ['listen']);
      ChapterBody body() =>
          tester.widget<ChapterBody>(find.byType(ChapterBody));
      final text = body().text;
      final page = tester.widget<ReaderPage>(find.byType(ReaderPage));
      Narration at(int index, {bool remember = true}) => Narration.forChapter(
        page.book,
        index,
        (title: 'Dawn', text: text),
        remember: remember,
      );
      final narration = at(0);
      final offset = text.indexOf('Last sentence.');
      await platform.emit(tester, at(1).id, 'speaking', offset);
      expect(body().focus, isNull);
      await platform.emit(tester, narration.id, 'speaking', offset);
      final focus = TextRange(start: offset, end: text.length);
      expect(body().focus, focus);
      await session.settings.update(incognito: true);
      await tester.pumpAndSettle();
      await platform.emit(tester, narration.id, 'speaking', offset);
      expect(body().focus, isNull);
      final private = at(0, remember: false);
      await platform.emit(tester, private.id, 'speaking', offset);
      expect(body().focus, focus);
      await session.settings.update(incognito: false);
      await tester.pumpAndSettle();
      await platform.emit(tester, narration.id, 'speaking', offset);
      expect(body().focus, focus);
      expect(currentReaderProgress(tester), greaterThan(0));
      await session.settings.saveReaderOptions(
        session.settings.readerOptions.copyWith(mode: ReadingMode.paged),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Last sentence.'), findsOneWidget);
      await tester.tap(find.byTooltip('Next chapter'));
      await tester.pumpAndSettle();
      ChapterBody content() =>
          tester.widget<PagedChapter>(find.byType(PagedChapter)).content;
      expect(content().text, 'A short chapter.');
      expect(content().focus, isNull);
      await platform.emit(tester, narration.id, 'speaking', 1);
      expect(content().focus, isNull);
      await platform.emit(tester, narration.id, 'idle', 0);
      unawaited(listener.cancel());
      await tester.pumpAndSettle();
      expect(calls, ['listen', 'cancel']);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  testWidgets(
    'Listen shares a delayed profile load and retires it on a chapter turn',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final profiles = Completer<SpeechProfiles>();
      final before = testAudioStudioStore;
      var loads = 0;
      testAudioStudioStore = SpeechProfileFixture()
        ..onLoad = () {
          loads++;
          return profiles.future;
        };
      addTearDown(() => testAudioStudioStore = before);
      final platform = _SpeechPlatform();
      await open(tester, paged: false);
      final labels = tester.element(find.byType(ReaderNavigationBar)).l10n;
      for (var tap = 0; tap < 2; tap++) {
        tester.semantics.tap(find.semantics.byLabel(labels.bookListen));
        await tester.pumpAndSettle();
      }
      expect(loads, 1);
      await tester.tap(find.byTooltip(labels.nextChapter));
      await tester.pumpAndSettle();
      profiles.complete(const SpeechProfiles(items: [], revision: 1));
      await tester.pumpAndSettle();
      expect(find.byType(SpeechSheet), findsNothing);
      expect(platform.calls, isEmpty);
      expect(
        tester.widget<ChapterBody>(find.byType(ChapterBody)).text,
        'A short chapter.',
      );

      tester.semantics.tap(find.semantics.byLabel(labels.bookListen));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final sheet = tester.widget<SpeechSheet>(find.byType(SpeechSheet));
      expect(sheet.chapter.chapterIndex, 1);
      expect(loads, 2);
      await platform.emit(tester, sheet.chapter.id, 'idle', 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'a matching narration pauses once when leaving the full-screen player',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final library = PreviewLibrary(empty: true);
      const part = (title: 'Dawn', text: 'A synthetic spoken paragraph.');
      final book = await library.saveBook('Test book', 'Author', [
        (title: 'Prior', text: 'Earlier.'),
        part,
      ]);
      final settings = ReadingPreferences(null);
      final platform = _SpeechPlatform();
      final narration = Narration.forChapter(book, 1, part, remember: true);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  onPressed: () => openChapter(
                    context,
                    book: book,
                    library: library,
                    settings: settings,
                    index: 1,
                  ),
                  child: const Text('Open reader'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open reader'));
      await tester.pumpAndSettle();
      expect(platform.calls, isEmpty);
      final labels = tester.element(find.byType(ReaderNavigationBar)).l10n;
      tester.semantics.tap(find.semantics.byLabel(labels.bookListen));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await platform.emit(tester, narration.id, 'speaking', 1);
      expect(platform.calls, contains('listen'));
      final sheet = tester.widget<SpeechSheet>(find.byType(SpeechSheet));
      expect(sheet.book, isNotNull);
      expect(sheet.settings, same(settings));
      final available = sheet.chapterAvailable!;
      expect(available(-2), isFalse);
      expect(available(-1), isTrue);
      expect(available(0), isTrue);
      expect(available(1), isFalse);
      final load = sheet.loadNextChapter!;
      expect((await load(-1))?.title, 'Test book · Prior');
      expect((await load(0))?.text, part.text);
      expect(await load(-2), isNull);
      expect(await load(1), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(platform.calls.where((value) => value == 'pause'), hasLength(1));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsNothing);
      expect(platform.calls.where((value) => value == 'pause'), hasLength(1));
      await platform.emit(tester, narration.id, 'idle', 0);
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );
}

class _SpeechPlatform {
  _SpeechPlatform() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('dev.nextreader.app/speech/state'),
      MockStreamHandler.inline(
        onListen: (_, sink) {
          calls.add('listen');
          _events = sink;
        },
        onCancel: (_) => calls.add('cancel'),
      ),
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.nextreader.app/speech'),
      (request) async {
        calls.add(request.method);
        return null;
      },
    );
  }

  late MockStreamHandlerEventSink _events;
  final calls = <String>[];

  Future<void> emit(
    WidgetTester tester,
    String id,
    String phase,
    int start,
  ) async {
    _events.success({'id': id, 'phase': phase, 'offset': start});
    await tester.pumpAndSettle();
  }
}
