import 'dart:async';

import 'package:flutter/services.dart';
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

import '../l10n/feature_locale.dart';
import 'reader_controls.dart';

class _Library extends PreviewLibrary {
  _Library() : super(empty: true);

  final writes = <(int, double)>[];
  int? failOnce;
  Completer<void>? blocked;
  Future<List<ChapterInfo>>? pendingContents;

  @override
  Future<List<ChapterInfo>> contents(int id) =>
      pendingContents ?? super.contents(id);

  @override
  Future<Chapter> read(int id, int chapter) async {
    final pending = blocked;
    blocked = null;
    if (pending != null) await pending.future;
    if (failOnce == chapter) {
      failOnce = null;
      throw StateError('private chapter detail');
    }
    return super.read(id, chapter);
  }

  @override
  Future<void> position(int id, int chapter, double progress) {
    writes.add((chapter, progress));
    return super.position(id, chapter, progress);
  }

  Future<Book> get latest async => (await books()).single;
}

const _openButton = Key('continue-reading');

Future<_Library> _mount(
  WidgetTester tester, {
  ReadingMode mode = ReadingMode.continuous,
  bool incognito = false,
  bool search = false,
  int paragraphs = 120,
  String language = 'es',
  double scale = 1,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(const Size(360, 740));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  await settings.saveReaderOptions(
    ReaderOptions(mode: mode, transitions: false),
  );
  await settings.update(incognito: incognito);
  final library = _Library();
  // Identical text can still belong to separate chapters.
  final text = 'La luz sobre el puerto.\n' * paragraphs;
  final saved = await library.saveBook('El faro', 'Luz', [
    (title: 'Alba', text: text),
    (title: 'Ocaso', text: text),
  ]);
  await library.position(saved.id, 0, .31);
  library.writes.clear();
  final start = text.lastIndexOf('puerto');
  final hit = (
    index: 0,
    title: 'Alba',
    start: start,
    end: start + 6,
    excerpt: 'puerto',
  );
  await tester.pumpWidget(
    ReadingScope(
      preferences: settings,
      child: localizedFeature(
        Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              key: _openButton,
              onPressed: () async {
                final book = await library.latest;
                if (!context.mounted) return;
                await openChapter(
                  context,
                  book: book,
                  library: library,
                  settings: settings,
                  index: book.chapter,
                  focus: search
                      ? NotebookTarget.search(book.id, hit, 'puerto')
                      : null,
                );
              },
              child: const Text('Leer'),
            ),
          ),
        ),
        language: language,
        scale: scale,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return library;
}

AppStrings _labels(WidgetTester tester) =>
    tester.element(find.byType(ReaderPage)).l10n;

double _page(WidgetTester tester) =>
    tester.widget<PageView>(find.byType(PageView)).controller!.page!;

Future<void> _seek(WidgetTester tester) async {
  final slider = await readerProgressSlider(tester);
  slider.onChangeStart!(slider.value);
  slider.onChanged!(.63);
  slider.onChangeEnd!(.63);
  await tester.pumpAndSettle();
  expect(currentReaderProgress(tester), greaterThan(.45));
}

Future<void> _leave(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.byType(ReaderPage), findsNothing);
}

void _expectControls(bool visible) {
  final count = visible ? findsOneWidget : findsNothing;
  expect(find.byType(ReaderTopBar), count);
  expect(find.byType(ReaderNavigationBar), count);
}

void _expectLoading(WidgetTester tester) {
  _expectControls(false);
  expect(find.byType(CircularProgressIndicator), findsOneWidget);
  final back = find.byType(BackButton);
  final labels = MaterialLocalizations.of(tester.element(back));
  expect(
    find.byTooltip(labels.backButtonTooltip).hitTestable(),
    findsOneWidget,
  );
  expect(find.byType(AppBar), findsNothing);
}

void main() {
  testWidgets(
    'toggling controls leaves the visible prose and position intact',
    (tester) async {
      await _mount(tester, paragraphs: 420);
      await tapVisible(tester, find.byKey(_openButton));
      final scroll = find.byKey(const Key('reader-scroll'));
      final position = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!
          .position;
      final extent = position.maxScrollExtent;
      final offset = position.pixels;
      final chapter = find.byType(ChapterBody);
      final blocks = find.descendant(
        of: chapter,
        matching: find.byType(RichText),
      );
      final prose = tester.widgetList<RichText>(blocks).toList();
      expect(prose.length, greaterThan(1));
      expect(offset, closeTo(.31 * extent, .001));

      for (final visible in [false, true]) {
        await tester.tapAt(tester.getCenter(scroll));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('reader-chapter-slider')),
          visible ? findsOneWidget : findsNothing,
        );
        expect(position.maxScrollExtent, extent);
        expect(position.pixels, offset);
        expect(tester.widgetList<RichText>(blocks), orderedEquals(prose));
      }

      final settings = tester
          .widget<ReadingScope>(find.byType(ReadingScope))
          .notifier!;
      await settings.saveReaderOptions(
        settings.readerOptions.copyWith(selectable: true),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: chapter, matching: find.byType(EditableText)),
        findsOneWidget,
      );
      expect(position.maxScrollExtent, closeTo(extent, 1));
      expect(position.pixels, closeTo(offset, 1));
      await _leave(tester);
    },
    semanticsEnabled: false,
  );

  testWidgets('continuous chapters paint at the saved or new position', (
    tester,
  ) async {
    final library = await _mount(tester);
    final ready = Completer<void>();
    library.blocked = ready;
    await tester.tap(find.byKey(_openButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ChapterBody), findsNothing);
    _expectLoading(tester);

    final frames = <double>[];
    void firstPaint(Duration _) {
      final view = tester.widget<SingleChildScrollView>(
        find.byKey(const Key('reader-scroll')),
      );
      final position = view.controller!.position;
      frames.add(position.pixels / position.maxScrollExtent);
    }

    tester.binding.addPostFrameCallback(firstPaint);
    ready.complete();
    await tester.idle();
    await tester.pumpAndSettle();
    _expectControls(true);
    expect(currentReaderProgress(tester), closeTo(.31, .000001));

    // The next chapter has the same text and finishes before the next frame.
    tester.binding.addPostFrameCallback(firstPaint);
    await tester.tap(find.byTooltip(_labels(tester).nextChapter));
    await tester.idle();
    await tester.pumpAndSettle();
    expect(currentReaderProgress(tester), 0);
    expect(frames, [closeTo(.31, .000001), 0.0]);
    await _leave(tester);
  });

  testWidgets(
    'Escape cancels a slow chapter lookup and restores keyboard focus',
    (tester) async {
      final library = await _mount(tester, language: 'ar', scale: 1.8);
      final rows = await library.contents((await library.latest).id);
      final pending = Completer<List<ChapterInfo>>();
      library.pendingContents = pending.future;
      final labels = tester.element(find.byKey(_openButton)).l10n;

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final opener = Focus.of(tester.element(find.text('Leer')));
      expect(opener.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.byType(ReaderPage), findsNothing);
      expect(find.text(labels.imageReaderLoadingChapters), findsOneWidget);
      final cancel = find.widgetWithText(TextButton, labels.cancel);
      expect(cancel.hitTestable(), findsOneWidget);
      expect(
        tester.widget<TextButton>(cancel).focusNode!.hasPrimaryFocus,
        isTrue,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(cancel, findsNothing);
      expect(opener.hasPrimaryFocus, isTrue);
      library.pendingContents = null;
      pending.complete(rows);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsNothing);
      expect(library.writes, isEmpty);
      expect(opener.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPage), findsOneWidget);
      expect(currentReaderProgress(tester), closeTo(.31, .000001));
      await _leave(tester);
    },
  );

  testWidgets('a delayed opening has a localized Back at the RTL start', (
    tester,
  ) async {
    final library = await _mount(tester, language: 'ar', scale: 1.8);
    final pending = library.blocked = Completer<void>();
    await tester.tap(find.byKey(_openButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    _expectLoading(tester);
    final back = find.byType(BackButton);
    expect(tester.getCenter(back).dx, greaterThan(180));
    await tester.tap(back);
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(library.writes, isEmpty);
    expect((await library.latest).progress, .31);
  });

  testWidgets('Escape during a turn keeps the last displayed position', (
    tester,
  ) async {
    final library = await _mount(tester);
    await tapVisible(tester, find.byKey(_openButton));
    await _seek(tester);
    final selected = currentReaderProgress(tester);
    final pending = library.blocked = Completer<void>();
    await tester.tap(find.byTooltip(_labels(tester).nextChapter));
    await tester.pump();
    _expectLoading(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    final saved = await library.latest;
    expect(saved.chapter, 0);
    expect(saved.progress, closeTo(selected, .001));
    expect(library.writes.map((write) => write.$1), isNot(contains(1)));
  });

  for (final visible in [true, false]) {
    testWidgets('turn failure and retry preserve controls visible=$visible', (
      tester,
    ) async {
      final library = await _mount(tester);
      await tapVisible(tester, find.byKey(_openButton));
      final labels = _labels(tester);
      final scroll = find.byKey(const Key('reader-scroll'));
      if (!visible) {
        await tester.tapAt(tester.getCenter(scroll));
        await tester.pumpAndSettle();
      }
      _expectControls(visible);
      library.failOnce = 1;
      final pending = library.blocked = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      _expectLoading(tester);
      expect(
        find.bySemanticsLabel(labels.readerShowControls('Ocaso')),
        findsNothing,
      );
      pending.complete();
      await tester.pumpAndSettle();
      _expectControls(visible);
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      expect(find.text(labels.retry).hitTestable(), findsOneWidget);
      expect((await library.latest).chapter, 0);

      final retry = library.blocked = Completer<void>();
      await tester.tap(find.text(labels.retry));
      await tester.pump();
      _expectLoading(tester);
      retry.complete();
      await tester.pumpAndSettle();
      _expectControls(visible);
      expect(scroll, findsOneWidget);
      if (!visible) {
        await tester.tapAt(tester.getCenter(scroll));
        await tester.pumpAndSettle();
        _expectControls(true);
      }
      expect(currentReaderProgress(tester), 0);
      await _leave(tester);
      expect((await library.latest).chapter, 1);
    });
  }

  for (final delayed in [false, true]) {
    testWidgets(
      delayed
          ? 'a superseded read cannot replace the last displayed position'
          : 'returning from a failed read retains the last displayed position',
      (tester) async {
        final library = await _mount(tester);
        await tapVisible(tester, find.byKey(_openButton));
        final labels = _labels(tester);
        // The last displayed chapter now differs from the original book row.
        await tapVisible(tester, find.byTooltip(labels.nextChapter));
        await _seek(tester);
        final selected = currentReaderProgress(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect((await library.latest).chapter, 1);
        expect((await library.latest).progress, closeTo(selected, .001));
        library.writes.clear();
        final pending = Completer<void>();
        if (delayed) {
          library.blocked = pending;
        } else {
          library.failOnce = 0;
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        if (delayed) {
          expect(library.blocked, isNull);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
        } else {
          await tester.pumpAndSettle();
          expect(find.text(labels.retry), findsOneWidget);
        }
        // The toolbar hides its slider, but chapter shortcuts stay active.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        pending.complete();
        await tester.pumpAndSettle();
        expect(currentReaderProgress(tester), closeTo(selected, .001));
        await _leave(tester);
        expect((await library.latest).chapter, 1);
        expect((await library.latest).progress, closeTo(selected, .001));
        expect(library.writes, isNot(contains((1, 0.0))));
      },
    );
  }

  testWidgets('reload saves the current location and reopening restores it', (
    tester,
  ) async {
    final library = await _mount(tester);
    final open = find.byKey(_openButton);
    await tapVisible(tester, open);
    await _seek(tester);
    final selected = currentReaderProgress(tester);
    await reloadReaderChapter(tester);
    expect(currentReaderProgress(tester), closeTo(selected, .001));
    expect((await library.latest).progress, closeTo(selected, .001));
    await _leave(tester);
    await tapVisible(tester, open);
    expect(currentReaderProgress(tester), closeTo(selected, .001));
    expect(library.writes, isNot(contains((0, 0.0))));
    await _leave(tester);
  });

  testWidgets(
    'initial read failure and reload failure retain their own anchor',
    (tester) async {
      final library = await _mount(tester);
      library.failOnce = 0;
      await tapVisible(tester, find.byKey(_openButton));
      expect(find.textContaining('private chapter detail'), findsNothing);
      expect(library.writes, isEmpty);
      final retry = find.text(_labels(tester).retry);
      await tapVisible(tester, retry);
      expect(currentReaderProgress(tester), closeTo(.31, .001));
      await _seek(tester);
      final selected = currentReaderProgress(tester);
      library.failOnce = 0;
      await reloadReaderChapter(tester);
      expect((await library.latest).progress, closeTo(selected, .001));
      await tapVisible(tester, retry);
      expect(currentReaderProgress(tester), closeTo(selected, .001));
      await _leave(tester);
      expect((await library.latest).progress, closeTo(selected, .001));
    },
  );

  testWidgets('a failed chapter switch retries at the new chapter start', (
    tester,
  ) async {
    final library = await _mount(tester);
    await tapVisible(tester, find.byKey(_openButton));
    await _seek(tester);
    final selected = currentReaderProgress(tester);
    final labels = _labels(tester);
    library.failOnce = 1;
    await tapVisible(tester, find.byTooltip(labels.nextChapter));
    expect((await library.latest).chapter, 0);
    expect((await library.latest).progress, closeTo(selected, .001));
    await tapVisible(tester, find.text(labels.retry));
    expect(currentReaderProgress(tester), 0);
    expect(library.writes.last, (1, 0.0));
    await tapVisible(tester, find.byTooltip(labels.previousChapter));
    expect(currentReaderProgress(tester), 0);
    expect(library.writes.last, (0, 0.0));
    await _leave(tester);
  });

  testWidgets('reload keeps the page but a second identical chapter does not', (
    tester,
  ) async {
    final library = await _mount(tester, mode: ReadingMode.paged);
    final pending = library.blocked = Completer<void>();
    await tester.tap(find.byKey(_openButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    _expectLoading(tester);
    pending.complete();
    await tester.idle();
    await tester.pump();
    // Fetch completed, but the saved page still needs to be laid out.
    _expectLoading(tester);
    await tester.pumpAndSettle();
    _expectControls(true);
    await _seek(tester);
    final selected = _page(tester);
    expect(selected, greaterThan(0));
    final labels = _labels(tester);
    await reloadReaderChapter(tester);
    expect(_page(tester), selected);
    expect(currentReaderProgress(tester), greaterThan(.45));
    await tapVisible(tester, find.byTooltip(labels.nextChapter));
    expect(_page(tester), 0);
    expect(currentReaderProgress(tester), 0);
    expect(library.writes.last, (1, 0.0));
    await _leave(tester);
  });

  testWidgets('retry still reaches the requested search result', (
    tester,
  ) async {
    final library = await _mount(tester, search: true);
    library.failOnce = 0;
    await tapVisible(tester, find.byKey(_openButton));
    await tapVisible(tester, find.text(_labels(tester).retry));
    final body = tester.widget<NotebookBody>(find.byType(NotebookBody));
    expect(body.target?.start, body.text.lastIndexOf('puerto'));
    expect(currentReaderProgress(tester), greaterThan(.7));
    await _leave(tester);
  });

  testWidgets('private reload keeps a transient position without saving it', (
    tester,
  ) async {
    final library = await _mount(tester, incognito: true);
    await tapVisible(tester, find.byKey(_openButton));
    await _seek(tester);
    final selected = currentReaderProgress(tester);
    await reloadReaderChapter(tester);
    expect(currentReaderProgress(tester), closeTo(selected, .001));
    await _leave(tester);
    expect(library.writes, isEmpty);
    expect((await library.latest).progress, .31);
  });

  testWidgets('an initial read arriving during close writes no history', (
    tester,
  ) async {
    final library = await _mount(tester);
    final pending = Completer<void>();
    library.blocked = pending;
    await tester.tap(find.byKey(_openButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(library.blocked, isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    _expectLoading(tester);
    await tester.binding.handlePopRoute();
    await tester.pump();
    // The route still exists until the reverse animation finishes.
    expect(find.byType(ReaderPage, skipOffstage: false), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(library.writes, isEmpty);
  });
}
