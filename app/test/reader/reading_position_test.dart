import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';
import 'package:nextreader/features/translation/translation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../../performance_test/fixtures.dart' show prose;
import '../l10n/feature_locale.dart';
import 'reader_controls.dart';

class _Library extends PreviewLibrary implements CheckedReaderPositions {
  _Library() : super(empty: true);

  ReaderPosition snapshot = (
    chapter: 0,
    progress: 0,
    lastRead: 0,
    revision: 'start',
  );
  int reads = 0;
  int legacy = 0;
  int _revision = 0;
  final attempts = <String>[];
  final writtenBooks = <int>{};
  Completer<void>? blocked;
  bool fail = false;
  bool mirrorShelf = false;

  void change(int chapter, double progress, {double? lastRead}) {
    final revision = ++_revision;
    snapshot = (
      chapter: chapter,
      progress: progress,
      lastRead: lastRead ?? revision.toDouble(),
      revision: 'step$revision',
    );
  }

  @override
  Future<ReaderPosition> readerPosition(int id) async {
    reads++;
    return snapshot;
  }

  @override
  Future<void> position(int id, int chapter, double progress) async {
    legacy++;
    throw StateError('unexpected unconditional save');
  }

  @override
  Future<PositionUpdate> savePosition(
    int id,
    int chapter,
    double progress, {
    required String expectedRevision,
  }) async {
    attempts.add(expectedRevision);
    writtenBooks.add(id);
    final wait = blocked;
    blocked = null;
    if (wait != null) await wait.future;
    if (fail) throw StateError('private write detail');
    if (expectedRevision != snapshot.revision) {
      return (saved: false, current: snapshot);
    }
    double? lastRead;
    if (mirrorShelf) {
      // Keep the shelf and checked snapshot on the same successful write.
      await super.position(id, chapter, progress);
      lastRead = (await books()).single.lastRead;
    }
    change(chapter, progress, lastRead: lastRead);
    return (saved: true, current: snapshot);
  }
}

class _Prepared extends _Library implements PreparedChapterReader {
  final prepared = <int>[];
  Completer<void>? loading;
  int? failOnce;
  Chapter? replacement;

  @override
  Future<PreparedReading> readPrepared(
    int id,
    int index, {
    void Function(ReaderPosition)? onPosition,
  }) async {
    prepared.add(index);
    final start = snapshot;
    final wait = loading;
    loading = null;
    if (wait != null) await wait.future;
    onPosition?.call(start);
    if (failOnce == index) {
      failOnce = null;
      throw StateError('private chapter detail');
    }
    final chapter = replacement ?? await read(id, index);
    return (
      original: chapter,
      prepared: chapter,
      images: null,
      highlightOffsets: null,
    );
  }
}

class _Opening extends _Prepared implements ReaderChapterOpener {
  String? translation;
  bool unavailable = false;
  final openings = <int>[];

  @override
  Future<OpenedReading> openReading(int id, int index) async {
    openings.add(index);
    final position = snapshot;
    final reading = await super.readPrepared(id, index);
    return (
      reading: reading,
      position: position,
      translation: translation,
      translationUnavailable: unavailable,
    );
  }
}

class _DirectOpening extends _Opening
    implements ChapterHeadingReader, ReviewedChapters {
  final headings = <int>[];
  final blockedHeadings = <int, Completer<void>>{};

  @override
  Future<ChapterInfo?> readHeading(int bookId, int index) async {
    headings.add(index);
    final gate = blockedHeadings[index];
    if (gate != null) await gate.future;
    return (
      title: (await read(bookId, index)).title,
      bookmarked: false,
      available: true,
      wasRead: false,
      addedAt: 0.0,
      uploadedAtMs: null,
    );
  }

  @override
  Future<ChapterCatalog?> chapterCatalog(
    int bookId, {
    bool Function()? current,
  }) => fail('Direct turns must not read the entire catalog');

  @override
  Future<ChapterFlagChange> changeChapterFlags(
    int bookId,
    List<int> indices, {
    required bool bookmark,
    required bool value,
    required String revision,
  }) => fail('Unexpected change to chapter flags');
}

class _FilteredOpening extends _DirectOpening implements ChapterStepReader {
  final steps = <int>[];
  Completer<void>? blockedStep;

  @override
  Future<({int index, String title})?> adjacentChapter(
    int bookId,
    int anchor, {
    required bool forward,
    required bool unreadOnly,
    required bool offlineOnly,
    required bool skipRepeat,
  }) async {
    expect(offlineOnly, isTrue);
    final index = anchor + (forward ? 1 : -1);
    steps.add(index);
    final wait = blockedStep;
    blockedStep = null;
    if (wait != null) await wait.future;
    return (index: index, title: (await read(bookId, index)).title);
  }
}

class _Preloading extends _Opening implements ReaderPreloader {
  final preparedAhead = <int>[];
  final resumed = <int>[];
  bool changed = false;

  @override
  Future<PreloadedReading?> preloadReading(int id, int index) async {
    preparedAhead.add(index);
    return (
      bookId: id,
      index: index,
      identity: 'previous-edition',
      reading: await readPrepared(id, index),
    );
  }

  @override
  Future<OpenedReading?> openPreloaded(PreloadedReading chapter) async {
    resumed.add(chapter.index);
    if (changed) return null;
    return (
      reading: chapter.reading,
      position: snapshot,
      translation: translation,
      translationUnavailable: unavailable,
    );
  }
}

Future<ReadingPreferences> _open(
  WidgetTester tester,
  _Library library, {
  bool incognito = false,
  int chapterCount = 2,
  String? secondChapterText,
  String language = 'es',
  double scale = 1,
  Size viewport = const Size(360, 740),
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(viewport);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(() => expect(library.legacy, 0));
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  await settings.saveReaderOptions(const ReaderOptions(transitions: false));
  await settings.update(incognito: incognito);
  final book = await library.saveBook('El faro', 'Luz', [
    (title: 'Alba', text: 'Amanece sobre el puerto.\n' * 120),
    (title: 'Ocaso', text: secondChapterText ?? 'Cae la noche.\n' * 100),
    for (var i = 2; i < chapterCount; i++) (title: 'Capítulo $i', text: 'Luz'),
  ]);
  await tester.pumpWidget(
    ReadingScope(
      preferences: settings,
      child: localizedFeature(
        Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                final latest = library.mirrorShelf
                    ? (await library.books()).single
                    : book;
                if (!context.mounted) return;
                await openChapter(
                  context,
                  book: latest,
                  library: library,
                  settings: settings,
                  index: latest.chapter,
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
  await tapVisible(tester, find.text('Leer'));
  return settings;
}

AppStrings _labels(WidgetTester tester) =>
    tester.element(find.byType(ReaderPage)).l10n;

Future<void> _seek(WidgetTester tester, double next) async {
  final slider = await readerProgressSlider(tester);
  slider.onChangeStart!(slider.value);
  slider.onChanged!(next);
  slider.onChangeEnd!(next);
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'direct turns share a pending heading and discard a superseded turn',
    (tester) async {
      final library = _DirectOpening();
      await _open(tester, library, chapterCount: 2049);
      expect(library.headings, [0]);
      final next = library.blockedHeadings[1] = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(find.byType(ReaderTopBar), findsNothing);
      expect(find.byType(ReaderNavigationBar), findsNothing);
      expect(find.byType(BackButton).hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      expect(library.headings, [0, 1]);
      expect(library.openings, [0]);
      next.complete();
      await tester.pumpAndSettle();
      expect(library.openings, [0, 1]);
      expect(find.byType(ReaderTopBar), findsOneWidget);
      expect(find.byType(ReaderNavigationBar), findsOneWidget);

      final lateTurn = library.blockedHeadings[2] = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(library.headings, [0, 1, 2, 0]);
      expect(library.openings, [0, 1, 0]);
      lateTurn.complete();
      await tester.pumpAndSettle();
      expect(library.openings, [0, 1, 0]);
      expect(
        tester.widget<ChapterBody>(find.byType(ChapterBody)).text,
        startsWith('Amanece sobre el puerto.'),
      );
      await _back(tester);
    },
  );

  testWidgets(
    'filtered turns share a slow heading and honor the latest direction',
    (tester) async {
      final library = _FilteredOpening();
      final settings = await _open(tester, library, chapterCount: 2049);
      await settings.saveReaderOptions(
        settings.readerOptions.copyWith(offlineChapterSteps: true),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(library.openings, [0, 1]);

      final heading = library.blockedHeadings[2] = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(library.steps, [1, 2]);
      expect(library.headings, [0, 1, 2]);

      final reverse = library.blockedStep = Completer<void>();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(library.steps, [1, 2, 0]);
      heading.complete();
      await tester.pump();
      expect(library.openings, [0, 1]);
      expect(library.snapshot.chapter, 1);

      reverse.complete();
      await tester.pumpAndSettle();
      expect(library.openings, [0, 1, 0]);
      expect(library.snapshot.chapter, 0);
      expect(find.byType(ReaderNavigationBar), findsOneWidget);
      await _back(tester);
    },
  );

  testWidgets(
    'staged chapter opens with the new translation and no second preparation',
    (tester) async {
      final library = _Preloading();
      final settings = await _open(tester, library);
      await settings.update(preloadNextChapter: true, autoTranslateNext: true);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(library.preparedAhead, [1]);
      expect(library.openings, [0]);
      library.translation = 'A newly saved translation.';
      await tapVisible(tester, find.byTooltip(_labels(tester).nextChapter));
      expect(library.resumed, [1]);
      expect(library.openings, [0]);
      expect(library.prepared, [0, 1]);
      expect(
        tester.widget<ChapterBody>(find.byType(ChapterBody)).text,
        library.translation,
      );
      await _back(tester);
    },
  );

  for (final change in ['revision', 'privacy', 'memory']) {
    testWidgets('preload falls back to explicit open after a $change change', (
      tester,
    ) async {
      final library = _Preloading();
      final settings = await _open(tester, library);
      await settings.update(preloadNextChapter: true);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(library.preparedAhead, [1]);
      switch (change) {
        case 'revision':
          library.changed = true;
        case 'privacy':
          await settings.update(incognito: true);
        case 'memory':
          tester.binding.handleMemoryPressure();
      }
      await tester.pump();
      await tapVisible(tester, find.byTooltip(_labels(tester).nextChapter));
      expect(library.resumed, change == 'revision' ? [1] : isEmpty);
      expect(library.openings, [0, 1]);
      await _back(tester);
    });
  }

  testWidgets('a chapter and its translation share the same opening', (
    tester,
  ) async {
    final library = _Opening();
    final settings = await _open(tester, library);
    await settings.update(showTranslatedContent: true);
    await tester.pumpAndSettle();
    String body() => tester.widget<ChapterBody>(find.byType(ChapterBody)).text;
    expect(body(), startsWith('Amanece sobre el puerto.'));
    expect(library.attempts, ['start']);
    expect(library.reads, 0);

    // A newer edition now owns this key. An absent match on reload is final.
    final id = tester.widget<ReaderPage>(find.byType(ReaderPage)).book.id;
    addTearDown(() => savedTranslations.delete(id, chapterIndex: 0));
    await savedTranslations.save(
      SavedTranslation(
        bookId: id,
        chapterIndex: 0,
        title: 'Alba',
        sourceLang: 'es',
        targetLang: 'en',
        text: 'Different edition.',
        updatedAtMs: 1,
      ),
      original: 'Otra edición.',
    );
    final labels = _labels(tester);
    await reloadReaderChapter(tester);
    expect(body(), startsWith('Amanece sobre el puerto.'));
    expect(find.text(labels.savedTranslationLoadFailed), findsNothing);

    library.translation = 'Dawn at the harbour.';
    await reloadReaderChapter(tester);
    expect(body(), 'Dawn at the harbour.');
    expect(library.openings, [0, 0, 0]);
    await _back(tester);
  });

  testWidgets('a failed translation still opens a private chapter', (
    tester,
  ) async {
    final library = _Opening()..unavailable = true;
    await _open(tester, library, incognito: true);
    expect(
      find.text('No se pudo cargar la traducción guardada.'),
      findsOneWidget,
    );
    expect(
      tester.widget<ChapterBody>(find.byType(ChapterBody)).text,
      startsWith('Amanece sobre el puerto.'),
    );
    await _back(tester);
    expect(library.attempts, isEmpty);
    expect(library.reads, 0);
  });

  testWidgets('scrolling ahead prepares text without opening a translation', (
    tester,
  ) async {
    final library = _Opening();
    final settings = await _open(tester, library, incognito: true);
    await settings.saveReaderOptions(
      const ReaderOptions(mode: ReadingMode.infinite, transitions: false),
    );
    await tester.pumpAndSettle();
    await _seek(tester, .97);
    expect(library.prepared, [0, 1]);
    expect(library.openings, [0]);
    await _back(tester);
    expect(library.attempts, isEmpty);
  });

  for (final viewport in [
    const Size(320, 568),
    const Size(568, 320),
    const Size(700, 320),
  ]) {
    testWidgets(
      'a large RTL position notice keeps the controls reachable at $viewport',
      (tester) async {
        final library = _Prepared()..change(1, .84);
        await _open(
          tester,
          library,
          language: 'ar',
          scale: 1.8,
          viewport: viewport,
        );
        final labels = _labels(tester);
        expect(tester.takeException(), isNull);
        final scroll = find.byKey(const Key('reader-scroll'));
        expect(tester.getSize(scroll).height, viewport.height);
        final next = find.byTooltip(labels.nextChapter);
        expect(
          tester.getTopLeft(find.text(labels.readerPositionChanged)).dy,
          greaterThanOrEqualTo(0),
        );
        expect(
          tester.getBottomLeft(find.text(labels.readerPositionChanged)).dy,
          lessThan(tester.getTopLeft(next).dy),
        );
        await tapVisible(tester, next);
        await _back(tester);
        expect(find.text(labels.readerChoosePosition), findsOneWidget);
        await tapVisible(tester, find.text(labels.readerKeepSaved));
        expect(library.attempts, isEmpty);
        expect(library.snapshot.progress, .84);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'a prepared opening and queued writes use acknowledged revisions',
    (tester) async {
      final wait = Completer<void>();
      final library = _Prepared()..blocked = wait;
      await _open(tester, library);
      await _seek(tester, .43);
      expect(library.attempts, ['start']);
      wait.complete();
      await tester.pumpAndSettle();
      expect(library.attempts, ['start', 'step1']);
      expect(
        library.snapshot.progress,
        closeTo(currentReaderProgress(tester), .001),
      );
      await _back(tester);
      expect(library.reads, 0);
      expect(find.byType(ReaderPage), findsNothing);
    },
  );

  for (final grouped in [false, true]) {
    testWidgets(
      grouped ? 'closing during grouped prose reflow saves the last scroll' : 'closing during continuous reflow saves the last scroll for this book',
      (tester) async {
        final library = _Prepared()..mirrorShelf = grouped;
        final settings = await _open(
          tester,
          library,
          secondChapterText: grouped ? prose(420) : null,
        );
        await tapVisible(tester, find.byTooltip(_labels(tester).nextChapter));
        await _seek(tester, .43);
        expect(library.snapshot.chapter, 1);
        expect(library.snapshot.progress, closeTo(.43, .001));
        if (grouped) {
          expect(settings.readerOptions.selectable, isFalse);
          final blocks = find.descendant(
            of: find.byType(ChapterBody),
            matching: find.byType(RichText),
          );
          expect(tester.widgetList<RichText>(blocks).length, greaterThan(1));
        }

        final reader = find.byType(ReaderPage);
        final bookId = tester.widget<ReaderPage>(reader).book.id;
        final back = tester.widget<PopScope<void>>(
          find
              .descendant(of: reader, matching: find.byType(PopScope<void>))
              .first,
        );
        final scroll = tester
            .widget<SingleChildScrollView>(
              find.byKey(const Key('reader-scroll')),
            )
            .controller!;
        final extent = scroll.position.maxScrollExtent;
        final writes = library.attempts.length;
        // Leave a newer scroll pending inside the 350 ms save debounce.
        scroll.jumpTo(extent * .57);
        expect(currentReaderProgress(tester), closeTo(.57, .001));

        // Register before the settings listener queues its restoration. Deliver
        // Back synchronously after layout, while the old offset is still in use.
        double? transientFraction;
        tester.binding.addPostFrameCallback((_) {
          transientFraction = scroll.offset / scroll.position.maxScrollExtent;
          back.onPopInvokedWithResult!(false, null);
        });
        await settings.update(size: 36, leading: 2);
        await tester.pump();
        expect(transientFraction, lessThan(.57));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 500));

        expect(reader, findsNothing);
        expect(library.attempts, hasLength(writes + 1));
        expect(library.writtenBooks, {bookId});
        expect(library.snapshot.chapter, 1);
        expect(library.snapshot.progress, closeTo(.57, .001));

        if (grouped) {
          await tapVisible(tester, find.text('Leer'));
          expect(tester.widget<ReaderPage>(reader).book.id, bookId);
          final body = tester.widget<ChapterBody>(find.byType(ChapterBody));
          expect(body.text, prose(420));
          final reopened = tester
              .widget<SingleChildScrollView>(
                find.byKey(const Key('reader-scroll')),
              )
              .controller!
              .position;
          void expectRestored() {
            expect(currentReaderProgress(tester), closeTo(.57, .001));
            final visible = reopened.pixels / reopened.maxScrollExtent;
            expect(visible, closeTo(.57, .001));
          }

          expectRestored();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pumpAndSettle();
          expectRestored();
          await _back(tester);
          expect(reader, findsNothing);
          expect(library.snapshot.chapter, 1);
          expect(library.snapshot.progress, closeTo(.57, .001));
          expect(library.writtenBooks, {bookId});
        }
      },
      semanticsEnabled: !grouped,
    );
  }

  testWidgets('a shelf change during opening requires an explicit decision', (
    tester,
  ) async {
    // Only the visit time changed. The displayed chapter and offset still match.
    final library = _Prepared()..change(0, 0);
    await _open(tester, library);
    final labels = _labels(tester);
    await _seek(tester, .67);
    final here = currentReaderProgress(tester);
    expect(library.attempts, isEmpty);
    await _back(tester);
    expect(find.text('¿Qué posición quieres guardar?'), findsOneWidget);
    await tapVisible(tester, find.text(labels.cancel));
    expect(currentReaderProgress(tester), closeTo(here, .001));
    await _back(tester);
    // A second writer intervenes while the first decision is visible.
    library.change(1, .25);
    await tapVisible(tester, find.text(labels.readerUseCurrent));
    expect(library.attempts, ['step1']);
    expect(library.snapshot.progress, .25);
    expect(currentReaderProgress(tester), closeTo(here, .001));
    await _back(tester);
    expect(
      find.textContaining(labels.readerProgressPercent(25)),
      findsOneWidget,
    );
    await tapVisible(tester, find.text(labels.readerUseCurrent));
    expect(library.attempts, ['step1', 'step2']);
    expect(library.snapshot.progress, closeTo(here, .001));
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('a conflict blocks subsequent saves including chapter reload', (
    tester,
  ) async {
    final library = _Prepared();
    await _open(tester, library, language: 'ar');
    final labels = _labels(tester);
    library.change(1, .33);
    final other = library.snapshot;
    await _seek(tester, .44);
    await _seek(tester, .72);
    await reloadReaderChapter(tester);
    expect(library.attempts, ['start', 'step1']);
    await _back(tester);
    expect(find.text('أي موضع تريد حفظه؟'), findsOneWidget);
    await tapVisible(tester, find.text(labels.readerKeepSaved));
    expect(library.snapshot, other);
    expect(library.attempts, ['start', 'step1']);
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('a stale heading cannot display or save a different chapter', (
    tester,
  ) async {
    final library = _Opening();
    await _open(tester, library);
    final labels = _labels(tester);
    final saved = library.snapshot;
    library.replacement = (title: 'Otro capítulo', text: 'Replacement text');
    await tapVisible(tester, find.byTooltip(labels.nextChapter));
    expect(library.openings, [0, 1]);
    expect(find.text(labels.downloadChanged), findsOneWidget);
    expect(find.byType(ChapterBody), findsNothing);
    expect(library.snapshot, saved);
    expect(library.attempts, ['start']);

    library.replacement = null;
    await tapVisible(tester, find.text(labels.retry));
    expect(library.openings, [0, 1, 1]);
    expect(find.byType(ChapterBody), findsOneWidget);
    expect(library.snapshot.chapter, 1);
    await _back(tester);
  });

  testWidgets('a failed switch reviews only the last displayed position', (
    tester,
  ) async {
    final library = _Prepared();
    await _open(tester, library);
    final labels = _labels(tester);
    library.change(1, .86);
    await _seek(tester, .63);
    final here = currentReaderProgress(tester);
    expect(tester.getSize(find.byKey(const Key('reader-scroll'))).height, 740);
    expect(
      tester.getBottomLeft(find.text(labels.readerPositionChanged)).dy,
      lessThan(tester.getTopLeft(find.byTooltip(labels.nextChapter)).dy),
    );
    library.failOnce = 1;
    await tapVisible(tester, find.byTooltip(labels.nextChapter));
    expect(find.text(labels.retry), findsOneWidget);
    expect(find.textContaining('private chapter detail'), findsNothing);
    await _back(tester);
    expect(
      find.text(labels.readerComparePosition(2, 86, 1, (here * 100).round())),
      findsOneWidget,
    );
    expect(library.snapshot.progress, .86);
    await tapVisible(tester, find.text(labels.readerUseCurrent));
    expect(library.snapshot.chapter, 0);
    expect(library.snapshot.progress, closeTo(here, .001));
    expect(library.attempts, ['start', 'step1', 'step2']);
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('a failed short read can retry without a new baseline', (
    tester,
  ) async {
    final library = _Library()..fail = true;
    await _open(tester, library);
    final labels = _labels(tester);
    expect(library.attempts, ['start']);
    await _back(tester);
    expect(find.textContaining('private write detail'), findsNothing);
    expect(find.text(labels.readerSaveProgressFailed), findsWidgets);
    library.fail = false;
    await tapVisible(tester, find.text(labels.retry));
    expect(library.attempts, ['start', 'start']);
    expect(library.reads, 1);
    expect(library.snapshot.lastRead, greaterThan(0));
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('a private session neither fetches a checkpoint nor reviews', (
    tester,
  ) async {
    final library = _Library()..change(1, .9);
    await _open(tester, library, incognito: true);
    await _seek(tester, .45);
    await _back(tester);
    expect(library.reads, 0);
    expect(library.attempts, isEmpty);
    expect(find.byType(ReaderPage), findsNothing);
  });

  testWidgets('turning on privacy drops a queued write', (tester) async {
    final wait = Completer<void>();
    final library = _Prepared()..blocked = wait;
    final settings = await _open(tester, library);
    await _seek(tester, .7);
    await settings.update(incognito: true);
    wait.complete();
    await tester.pumpAndSettle();
    await _back(tester);
    expect(library.attempts, ['start']);
    expect(library.snapshot.progress, 0);
  });

  for (final changed in [false, true]) {
    testWidgets(
      'a pending exit never replaces a newer route (changed $changed)',
      (tester) async {
        final wait = Completer<void>();
        final library = _Prepared()..blocked = wait;
        await _open(tester, library);
        final labels = _labels(tester);
        await tester.binding.handlePopRoute();
        await tester.pump();
        final reader = tester.element(find.byType(ReaderPage));
        const cover = Key('new-route');
        unawaited(
          Navigator.of(reader).push<void>(
            MaterialPageRoute(builder: (_) => const Scaffold(key: cover)),
          ),
        );
        await tester.pumpAndSettle();
        if (changed) library.change(1, .9);
        wait.complete();
        await tester.pumpAndSettle();
        expect(find.byKey(cover), findsOneWidget);
        expect(find.text(labels.readerChoosePosition), findsNothing);
        await _back(tester);
        expect(find.byType(ReaderPage), findsOneWidget);
        await _back(tester);
        if (changed) {
          await tapVisible(tester, find.text(labels.readerKeepSaved));
          expect(library.snapshot.progress, .9);
        }
        expect(find.byType(ReaderPage), findsNothing);
      },
    );
  }

  testWidgets('a delayed opening cannot save or warn after closing', (
    tester,
  ) async {
    final library = _Opening();
    await _open(tester, library);
    final labels = _labels(tester);
    final pending = Completer<void>();
    library.loading = pending;
    library.unavailable = true;
    await tester.tap(find.byTooltip(labels.nextChapter));
    await tester.pump();
    expect(library.loading, isNull);
    await tester.binding.handlePopRoute();
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.text(labels.savedTranslationLoadFailed), findsNothing);
    expect(library.openings, [0, 1]);
    expect(library.attempts, ['start']);
    expect(library.snapshot.chapter, 0);
  });

  testWidgets(
    'cancelling exit releases a pending read without accepting a change',
    (tester) async {
      final library = _Prepared()..change(1, .6);
      await _open(tester, library);
      final labels = _labels(tester);
      final pending = Completer<void>();
      library.loading = pending;
      await tester.tap(find.byTooltip(labels.nextChapter));
      await tester.pump();
      expect(library.loading, isNull);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      pending.complete();
      await tester.pump();
      expect(find.text(labels.readerChoosePosition), findsOneWidget);
      await tester.tap(find.text(labels.cancel));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byTooltip(labels.previousChapter), findsOneWidget);
      expect(library.attempts, isEmpty);
      await _back(tester);
      await tapVisible(tester, find.text(labels.readerKeepSaved));
      expect(library.snapshot.progress, .6);
    },
  );
}
