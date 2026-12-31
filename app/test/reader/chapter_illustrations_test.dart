import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/motion.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/domain/notebook.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/reader/presentation/image_viewer.dart';
import 'package:omnira/features/reader/presentation/notebook/notebook.dart';
import 'package:omnira/features/reader/presentation/reader_navigation.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/reader/presentation/source_illustrated_action.dart';
import 'package:omnira/features/security/security_controller.dart'
    show SecurityScope;
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_illustrations.dart';
import 'package:omnira/features/sources/presentation/source_site.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import '../shelf/shelf_workflow_test.dart' show protectedShelf;
import '../sources/fixtures.dart';
import '../support/artwork.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

ChapterImage _image(
  int sequence,
  int offset, {
  int? prepared,
  String? alt,
  int width = 1,
  int height = 1,
}) => (
  sequence: sequence,
  offset: offset,
  preparedOffset: prepared,
  alt: alt,
  width: width,
  height: height,
  bytes: _png.length,
);

class _Library extends PreviewLibrary
    implements PreparedChapterReader, ChapterImageReader {
  _Library(this.images, {this.edited}) : super(empty: true);

  final List<ChapterImage> images;
  final String? edited;
  bool failNotes = false;
  @override
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  }) async {
    if (failNotes) throw StateError('private note');
    return super.notes(bookId, index: index, offset: offset, limit: limit);
  }

  final calls = <(int, int, int, String)>[];
  Future<Uint8List> Function() reply = () async => Uint8List.fromList(_png);

  @override
  Future<PreparedReading> readPrepared(
    int id,
    int index, {
    void Function(ReaderPosition)? onPosition,
  }) async {
    final raw = await read(id, index);
    return (
      original: raw,
      prepared: (title: raw.title, text: edited ?? raw.text),
      highlightOffsets: null,
      images: (revision: 'part-$index', items: images),
    );
  }

  @override
  Future<Uint8List> readChapterImage(
    int id,
    int index,
    int sequence,
    String revision,
  ) {
    calls.add((id, index, sequence, revision));
    return reply();
  }
}

Future<Book> _open(
  WidgetTester tester,
  _Library library, {
  String text = '',
  ReadingMode mode = ReadingMode.continuous,
  String language = 'es',
  int count = 1,
  double scale = 1,
  double resume = 0,
  Book? reopen,
  bool incognito = false,
  String imageMode = 'ltr',
  ReaderOptions? imageOptions,
  TextRange? focus,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(const Size(320, 640));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  await settings.update(
    incognito: incognito,
    preloadNextChapter: mode == ReadingMode.infinite,
  );
  await settings.saveImageReadingMode(imageMode);
  await settings.saveReaderOptions(
    imageOptions ??
        ReaderOptions(mode: mode, transitions: false, selectable: true),
  );
  var book =
      reopen ??
      await library.saveBook('Mar', 'Sol', [
        for (var i = 0; i < count; i++) (title: 'Parte $i', text: text),
      ]);
  if (resume > 0) {
    await library.position(book.id, 0, resume);
    book = (await library.books()).single;
  }
  await tester.pumpWidget(
    ReadingScope(
      preferences: settings,
      child: localizedFeature(
        ReaderPage(
          book: book,
          library: library,
          start: book.chapter,
          settings: settings,
          focus: focus == null
              ? null
              : NotebookTarget.search(book.id, (
                  index: 0,
                  title: 'Parte 0',
                  start: focus.start,
                  end: focus.end,
                  excerpt: text,
                ), focus.textInside(text)),
          chapters: [
            for (final row in await library.contents(book.id))
              (
                title: row.title,
                bookmarked: false,
                wasRead: false,
                available: true,
                addedAt: 0,
                uploadedAtMs: null,
              ),
          ],
        ),
        language: language,
        scale: scale,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return book;
}

// The reader overlays a fixed toolbar. Keep the target away from both bars.
Future<void> _tapInChapter(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(target.hitTestable());
  await tester.pumpAndSettle();
}

ReaderNavigationBar _bar(WidgetTester tester) =>
    tester.widget<ReaderNavigationBar>(find.byType(ReaderNavigationBar));
ImageChapterViewer _viewer(WidgetTester tester) =>
    tester.widget<ImageChapterViewer>(find.byType(ImageChapterViewer));
Slider _pages(WidgetTester tester) =>
    tester.widget<Slider>(find.byKey(const Key('reader-image-pages')));
Finder _retry(WidgetTester tester, int page) {
  final label = _labels(tester).readingFlowRetryImage(page);
  final compact = find.byTooltip(label);
  return compact.evaluate().isEmpty ? find.text(label) : compact;
}

Future<void> _tapRetry(WidgetTester tester, int page) async {
  await tester.tap(_retry(tester, page));
  // The viewer holds a single tap until it can rule out double-tap zoom.
  await tester.pump(kDoubleTapTimeout);
  await tester.pumpAndSettle();
}

AppStrings _labels(WidgetTester tester) =>
    tester.element(find.byType(ReaderPage)).l10n;
List<String> _prose(WidgetTester tester) => tester
    .widgetList<ChapterBody>(find.byType(ChapterBody))
    .map((body) => body.text)
    .toList();

class _OnlinePictures extends Store implements IllustratedSource {
  _OnlinePictures(this.origin);

  final String origin;
  final reads = <String>[];
  List<String> firstPages = const ['a'];
  Completer<void>? nextPlan;
  static const chapters = <IllustratedChapter>[
    (key: 'a', title: 'Uno', direction: null),
    (key: 'b', title: 'Dos', direction: null),
  ];

  @override
  Future<List<IllustratedChapter>> illustratedChapters(
    Source source,
    Uri book,
  ) async => chapters;

  @override
  Future<IllustratedPlan> illustratedPlan(
    Source source,
    Uri book,
    String chapter,
  ) async {
    final pending = nextPlan;
    nextPlan = null;
    if (pending != null) await pending.future;
    return (
      chapter: chapters.singleWhere((row) => row.key == chapter),
      origins: [origin],
      pages: [
        for (final key in chapter == 'a' ? firstPages : [chapter])
          (
            id: key,
            key: key,
            width: 1,
            height: 1,
            alt: null,
            beforeText: const <String>[],
            afterText: const <String>[],
          ),
      ],
      textOmitted: false,
      download: null,
    );
  }

  @override
  Future<Uint8List> illustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  }) async {
    reads.add(chapter);
    expect(approvedOrigins, [origin]);
    expect(approved(), isTrue);
    return Uint8List.fromList(_png);
  }

  @override
  Future<void> closeIllustratedPlan(
    Source source,
    Uri book,
    IllustratedPlan plan,
  ) async {}
}

class _ChapterPreview extends _OnlinePictures
    implements SelectedIllustratedSource {
  _ChapterPreview() : super(testSource.base.origin);

  final checks = <bool Function()>[];
  int cancellations = 0;
  IllustratedProgress? progress;

  @override
  IllustratedRequest<OpenIllustrations> openIllustratedChapter(
    Source source,
    Uri book,
    RemoteChapter chapter, {
    String? bookTitle,
    required IllustratedLink? link,
    required List<String> approvedOrigins,
    required bool adultConsent,
    required bool privateReading,
    required bool Function() current,
  }) => (
    result: () async {
      expect(link, isNull);
      expect(current(), isTrue);
      if (approvedOrigins.isEmpty) {
        return (plan: null, progress: null, cached: false);
      }
      expect(approvedOrigins, [origin]);
      checks.add(current);
      final plan = await illustratedPlan(
        source,
        book,
        chapter.url.pathSegments.last,
      );
      return (
        plan: plan,
        progress: privateReading ? null : progress,
        cached: false,
      );
    }(),
    cancel: () async {
      cancellations++;
    },
  );

  @override
  IllustratedRequest<Uint8List> requestIllustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
    bool trim = false,
  }) => (
    result: illustratedImage(
      source,
      book,
      chapter,
      page,
      approvedOrigins: approvedOrigins,
      approved: approved,
    ),
    cancel: () async {},
  );
}

class _RotatingPictures extends _OnlinePictures implements IllustratedLookup {
  _RotatingPictures() : super('https://second.example');

  final first = _OnlinePictures('https://first.example');
  final plans = <String>[];

  @override
  Future<Uint8List> illustratedImage(
    Source source,
    Uri book,
    String chapter,
    String page, {
    required List<String> approvedOrigins,
    required bool Function() approved,
  }) async {
    reads.add(chapter);
    expect(approvedOrigins, [plans.length == 1 ? first.origin : origin]);
    expect(approved(), isTrue);
    return Uint8List.fromList(_png);
  }

  @override
  Future<IllustratedIndex> illustratedIndex(Source source, Uri book) async => (
    chapters: const <IllustratedChapter>[],
    origins: source.origins,
    token: 'review',
  );

  @override
  IllustratedRequest<IllustratedIndex> resolveIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex review, {
    required bool Function() approved,
  }) {
    expect(approved(), isTrue);
    return (
      result: Future<IllustratedIndex>.value((
        chapters: _OnlinePictures.chapters,
        origins: review.origins,
        token: 'resolved',
      )),
      cancel: () async {},
    );
  }

  @override
  IllustratedRequest<IllustratedPlan> resolveIllustratedPlan(
    Source source,
    Uri book,
    IllustratedIndex index,
    String chapter, {
    required bool Function() approved,
  }) {
    expect(approved(), isTrue);
    plans.add(chapter);
    final host = plans.length == 1 ? first : this;
    return (
      result: host.illustratedPlan(source, book, chapter),
      cancel: () async {},
    );
  }

  @override
  Future<void> closeIllustratedIndex(
    Source source,
    Uri book,
    IllustratedIndex index,
  ) async {}
}

Future<
  ({ReadingPreferences settings, PreviewLibrary library, int Function() index})
>
_preview(
  WidgetTester tester,
  _ChapterPreview backend, {
  bool private = false,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final registry = SourceRegistry(backend);
  await registry.install([testSource], null);
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  await settings.update(incognito: private);
  await settings.saveImageReadingMode('ltr');
  final catalog = TestCatalog();
  final library = PreviewLibrary(empty: true);
  final downloads = SourceLibrary(library, registry, catalog, QueueProbe());
  addTearDown(downloads.dispose);
  final chapters = [
    for (final chapter in _OnlinePictures.chapters)
      (
        title: chapter.title,
        url: testSource.base.resolve(chapter.key),
        uploadedAtMs: null,
      ),
  ];
  final visit = IllustratedVisit();
  var index = 0;
  await tester.pumpWidget(
    SecurityScope(
      controller: await protectedShelf(),
      child: ReadingScope(
        preferences: settings,
        child: DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            StatefulBuilder(
              builder: (_, update) => previewIllustratedChapter(
                registry: registry,
                source: testSource,
                book: catalog.book,
                chapters: chapters,
                index: index,
                visit: visit,
                onSelected: (next) => update(() => index = next),
                onDownload: () => fail('No download was requested'),
                onText: () => fail('No text fallback was requested'),
              )!,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (settings: settings, library: library, index: () => index);
}

void main() {
  test(
    'a reopened preview records one visible visit at the same page',
    () async {
      const anchor = (chapterKey: 'a', pageKey: 'p', page: 2, offset: 450000);
      final writes = <(int, String)>[];
      final progress = IllustratedProgress(
        revision: 2,
        resume: anchor,
        bookmarks: const [],
        visitOnly: true,
        save: (revision, change, chapter, pageId, offset) async {
          writes.add((revision, pageId));
          return revision + 1;
        },
      );
      expect(progress.firstVisitFrame, isTrue);
      expect(
        await progress.write(
          anchor,
          'denied',
          IllustratedChange.resume,
          allowed: () => false,
        ),
        isFalse,
      );
      expect(
        await progress.write(
          anchor,
          'mark',
          IllustratedChange.bookmark,
          allowed: () => true,
        ),
        isFalse,
      );
      expect(writes, isEmpty);
      for (final page in ['opened', 'duplicate']) {
        expect(
          await progress.write(
            anchor,
            page,
            IllustratedChange.resume,
            allowed: () => true,
          ),
          isTrue,
        );
      }
      expect(writes, [(2, 'opened')]);
      expect(progress.firstVisitFrame, isFalse);
      expect(progress.bookmark('a'), isNull);
    },
  );

  for (final (private, rendered) in const [
    (false, true),
    (true, true),
    (false, false),
  ]) {
    testWidgets(
      'unsaved chapter return uses the page key only in a normal visit (private $private, rendered $rendered)',
      (tester) async {
        final backend = _ChapterPreview()
          ..firstPages = ['first', 'middle', 'last'];
        final visit = await _preview(tester, backend, private: private);
        final viewer = _viewer(tester);
        viewer.onProgress(.5);
        // Report the page outcome without depending on platform codec timing.
        final pictures = viewer.pictures;
        pictures.requests.onPageStatus!(
          pictures.index,
          1,
          pictures.images.revision,
          rendered,
        );
        viewer.onBoundary(ReadingAction.forward);
        await tester.pumpAndSettle();
        expect(visit.index(), 1);
        backend.firstPages = ['new', 'first', 'middle', 'last'];
        _viewer(tester).onBoundary(ReadingAction.backward);
        await tester.pumpAndSettle();
        expect(visit.index(), 0);
        expect(
          _viewer(tester).initialFraction,
          !private && rendered ? 2 / 3 : 0,
        );
        if (!private && rendered) {
          // Turn again before the restored picture reaches its first frame.
          final restored = _viewer(tester);
          final prior = restored.pictures;
          prior.requests.onPageStatus!(
            prior.index,
            2,
            prior.images.revision,
            false,
          );
          restored.onBoundary(ReadingAction.forward);
          await tester.pumpAndSettle();
          _viewer(tester).onBoundary(ReadingAction.backward);
          await tester.pumpAndSettle();
          expect(_viewer(tester).initialFraction, 2 / 3);
        }
        expect(await visit.library.books(), isEmpty);
      },
    );
  }

  for (final (private, preloaded) in const [
    (false, false),
    (false, true),
    (true, false),
  ]) {
    testWidgets(
      'unfinished preview turn without history keeps only a confirmed page '
      '(private $private, preloaded $preloaded)',
      (tester) async {
        final backend = _ChapterPreview()
          ..firstPages = ['first', 'middle', 'last'];
        final visit = await _preview(tester, backend, private: private);
        final viewer = _viewer(tester);
        final pictures = viewer.pictures;
        void report(int page, bool ready) => pictures.requests.onPageStatus!(
          pictures.index,
          page,
          pictures.images.revision,
          ready,
        );
        report(1, preloaded);
        viewer.onProgress(.5);
        if (!preloaded) report(1, true);
        report(2, false);
        viewer.onProgress(1);
        viewer.onBoundary(ReadingAction.forward);
        await tester.pumpAndSettle();
        expect(visit.index(), 1);

        backend.firstPages = ['new', 'first', 'middle', 'last'];
        _viewer(tester).onBoundary(ReadingAction.backward);
        await tester.pumpAndSettle();
        expect(visit.index(), 0);
        expect(_viewer(tester).initialFraction, private ? 0 : 2 / 3);
        expect(await visit.library.books(), isEmpty);
      },
    );
  }

  testWidgets('a cancelled illustrated refresh cannot retire its replacement', (
    tester,
  ) async {
    final backend = _ChapterPreview();
    await _preview(tester, backend);
    final refresh = find.byTooltip(
      tester.element(find.byType(ImageChapterViewer)).l10n.refresh,
    );
    final previous = backend.nextPlan = Completer<void>();
    await tester.tap(refresh);
    await tester.pump();
    expect(backend.checks, hasLength(2));
    final stale = backend.checks.last;
    final navigator = Navigator.of(
      tester.element(find.byType(ImageChapterViewer)),
    );
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
      ),
    );
    await tester.pump();
    navigator.pop();
    await tester.pump();
    await tester.pump();
    expect(backend.cancellations, 1);
    final latest = backend.nextPlan = Completer<void>();
    await tester.tap(refresh);
    await tester.pump();
    expect(backend.checks, hasLength(3));
    expect(stale(), isFalse);
    expect(backend.checks.last(), isTrue);
    previous.completeError(StateError('cancelled request'));
    await tester.pump();
    expect(backend.checks.last(), isTrue);
    expect(refresh, findsNothing);
    backend.firstPages = ['one', 'two'];
    latest.complete();
    await tester.pumpAndSettle();
    expect(_viewer(tester).pictures.images.items, hasLength(2));
    expect(backend.cancellations, 1);
  });

  for (final retirePrivacy in [false, true]) {
    testWidgets(
      'only a confirmed picture survives a pending turn (change privacy $retirePrivacy)',
      (tester) async {
        final saved = <String>[];
        final backend = _ChapterPreview()
          ..firstPages = ['first', 'middle', 'last']
          ..progress = IllustratedProgress(
            revision: 0,
            resume: null,
            bookmarks: const [],
            visitOnly: true,
            save: (revision, change, chapter, page, offset) async {
              saved.add(page);
              return revision + 1;
            },
          );
        final visit = await _preview(tester, backend);
        saved.clear();
        final viewer = _viewer(tester);
        final pictures = viewer.pictures;
        void report(int page, bool ready) => pictures.requests.onPageStatus!(
          pictures.index,
          page,
          pictures.images.revision,
          ready,
        );
        viewer.onProgress(.5);
        report(1, true);
        viewer.onProgress(1);
        report(2, false);
        if (retirePrivacy) {
          await visit.settings.update(incognito: true);
          await visit.settings.update(incognito: false);
          report(2, true);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(saved, retirePrivacy ? isEmpty : ['middle']);
        expect(await visit.library.books(), isEmpty);
      },
    );
  }

  testWidgets('a fast opposite turn cancels the first or last page animation', (
    tester,
  ) async {
    final library = _Library([for (var n = 0; n < 6; n++) _image(n, 0)]);
    await _open(
      tester,
      library,
      imageOptions: const ReaderOptions(transitions: true),
    );
    final viewer = tester.state<ImageChapterViewerState>(
      find.byType(ImageChapterViewer),
    );
    viewer.step(true);
    viewer.step(false);
    await tester.pumpAndSettle();
    expect(_pages(tester).value, 0);
    expect(library.calls.map((read) => read.$3), everyElement(lessThan(3)));
    viewer.seek(1);
    await tester.pumpAndSettle();
    viewer.step(false);
    viewer.step(true);
    await tester.pumpAndSettle();
    expect(_pages(tester).value, 1);
    expect(find.byType(ImageChapterViewer), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'online illustrated index loads chapters and images directly without website approval prompts',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final backend = _RotatingPictures();
      final registry = SourceRegistry(backend);
      await registry.install([testSource], null);
      final catalog = TestCatalog();
      final downloads = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(downloads.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: downloads,
          child: localizedFeature(
            Scaffold(
              body: SourceIllustratedAction.forSource(
                match: (source: testSource, book: catalog.book),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
      await tapVisible(tester, find.text(s.imageReaderOnline));
      expect(find.text(s.imageReaderLoadChapters), findsNothing);
      expect(find.widgetWithText(FilledButton, s.approve), findsNothing);
      expect(backend.plans, ['a']);
      expect(backend.reads, ['a']);
      expect(bookImages(), findsOneWidget);

      // The index only supplies opaque chapter keys and a separate image
      // origin. Neither may be used to construct a browser destination.
      final globe = find.byType(SourceSiteButton);
      expect(find.byTooltip(s.bookWebsite).hitTestable(), findsOneWidget);
      expect(tester.widget<SourceSiteButton>(globe).page, catalog.book.url);

      for (final title in ['Dos', 'Uno']) {
        await tapVisible(tester, find.byTooltip(s.chapters));
        await tapVisible(tester, find.text(title));
        expect(tester.widget<SourceSiteButton>(globe).page, catalog.book.url);
      }
      expect(find.widgetWithText(FilledButton, s.approve), findsNothing);
      expect(backend.plans, ['a', 'b', 'a']);
      expect(backend.reads, ['a', 'b', 'a']);
      expect(bookImages(), findsOneWidget);
    },
  );

  for (final temporary in [true, false]) {
    testWidgets(
      temporary
          ? 'chapter-only image hosts load directly across chapters without approval prompts'
          : 'installed image hosts load directly across chapters without approval prompts',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final origin = temporary
            ? 'https://pages.example'
            : testSource.base.origin;
        final backend = _OnlinePictures(origin);
        final registry = SourceRegistry(backend);
        await registry.install([testSource], null);
        final catalog = TestCatalog();
        final downloads = SourceLibrary(
          PreviewLibrary(empty: true),
          registry,
          catalog,
          QueueProbe(),
        );
        addTearDown(downloads.dispose);
        await tester.pumpWidget(
          DownloadScope(
            downloads: downloads,
            child: localizedFeature(
              Scaffold(
                body: SourceIllustratedAction.forSource(
                  match: (source: testSource, book: catalog.book),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final s = tester.element(find.byType(SourceIllustratedAction)).l10n;
        await tapVisible(tester, find.text(s.imageReaderOnline));
        expect(find.widgetWithText(FilledButton, s.approve), findsNothing);
        expect(backend.reads, ['a']);
        _viewer(tester).onAction(ReadingAction.controls);
        await tester.pumpAndSettle();
        expect(find.byType(AppBar), findsNothing);
        final loading = backend.nextPlan = Completer<void>();
        _viewer(tester).onBoundary(ReadingAction.forward);
        await tester.pump();
        expect(find.byType(AppBar), findsNothing);
        expect(find.byType(BackButton).hitTestable(), findsOneWidget);
        expect(find.byType(LoadingSpinner), findsOneWidget);
        expect(backend.reads, ['a']);
        loading.complete();
        await tester.pumpAndSettle();
        expect(find.widgetWithText(FilledButton, s.approve), findsNothing);
        expect(backend.reads, ['a', 'b']);
        expect(find.byType(AppBar), findsNothing);
      },
    );
  }

  testWidgets(
    'a mixed chapter preserves the original quote after a non-BMP character and an illustration',
    (tester) async {
      final library = _Library([_image(4, 6, alt: 'La orilla')]);
      final book = await _open(tester, library, text: 'Mar 🌊luz');
      expect(library.calls, [(book.id, 0, 4, 'part-0')]);
      expect(_prose(tester), ['Mar 🌊', 'luz']);
      final picture = find.bySemanticsLabel('La orilla');
      expect(picture, findsOneWidget);
      expect(
        tester.getTopLeft(picture).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.byType(ChapterBody).first).dy,
        ),
      );
      expect(
        tester.getBottomLeft(picture).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(ChapterBody).last).dy),
      );
      tester.widget<ChapterBody>(find.byType(ChapterBody).last).onAnnotate!(
        const TextRange(start: 0, end: 3),
      );
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text(_labels(tester).readingFlowHighlight));
      final note = (await library.notes(book.id)).single;
      expect((note.start, note.end, note.quote), (6, 9, 'luz'));
      final tail = tester.widget<ChapterBody>(find.byType(ChapterBody).last);
      expect(tail.spans!.single.style?.backgroundColor, isNotNull);
      expect(library.calls, hasLength(1));
    },
  );

  testWidgets('the prepared text uses its own mapped position', (tester) async {
    final library = _Library([_image(3, 6, prepared: 4)], edited: 'Sol luz');
    await _open(tester, library, text: 'Mar 🌊luz');
    expect(_prose(tester), ['Sol ', 'luz']);
    expect(
      find.bySemanticsLabel(_labels(tester).chapterIllustration(1)),
      findsOneWidget,
    );
  });

  testWidgets(
    'a missing prepared map offers the original without guessing or reading images',
    (tester) async {
      final library = _Library([_image(2, 6)], edited: 'Sol luz');
      await _open(tester, library, text: 'Mar 🌊luz', scale: 1.6);
      final labels = _labels(tester);
      expect(_prose(tester), ['Sol luz']);
      expect(library.calls, isEmpty);
      expect(find.text(labels.chapterIllustrationsOriginal), findsOneWidget);
      await _tapInChapter(tester, find.text(labels.showOriginal));
      expect(_prose(tester), ['Mar 🌊', 'luz']);
      expect(library.calls, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide pages turn by half and reverse independently in the vertical strip',
    (tester) async {
      final library = _Library([_image(0, 0, width: 20, height: 10)]);
      await _open(tester, library);
      final s = _labels(tester);

      Future<void> choose(String label) async {
        final menu = find.descendant(
          of: find.byType(ImageChapterViewer),
          matching: find.byTooltip(s.readerActions),
        );
        await tester.tap(menu);
        await tester.pumpAndSettle();
        final item = find.ancestor(
          of: find.text(label),
          matching: find.bySubtype<PopupMenuItem<Object>>(),
        );
        await _tapInChapter(tester, item);
      }

      await choose(s.readingFlowImageDisplay);
      await _tapInChapter(tester, find.text(s.readingFlowSplitOrder).first);
      await _tapInChapter(tester, find.text(s.readingFlowSplitOrder).last);
      await _tapInChapter(tester, find.text(s.apply));

      double center() {
        final viewer = find.byType(InteractiveViewer);
        final size = tester.getSize(viewer);
        final zoom = tester.widget<InteractiveViewer>(viewer);
        final point = zoom.transformationController!.toScene(
          size.center(Offset.zero),
        );
        return point.dx / size.width;
      }

      expect(center(), closeTo(.25, .001));
      await tester.tap(
        find.widgetWithText(TextButton, s.readingFlowSecondHalf),
      );
      await tester.pumpAndSettle();
      expect(center(), closeTo(.75, .001));
      expect(find.byTooltip(s.readingFlowFirstHalf), findsOneWidget);

      // Supply the decoded frame directly so codec timing cannot affect the
      // check of which source rectangle the reader paints above the other.
      final art = (await tester.runAsync(
        () => createTestImage(width: 20, height: 10, cache: false),
      ))!;
      addTearDown(art.dispose);
      void expectStrip(Rect top, Rect bottom) {
        final image = bookImages();
        final size = tester.getSize(image);
        expect(size.height, closeTo(size.width * 2, .001));
        final frame = tester.widget<Image>(image).frameBuilder!(
          tester.element(image),
          RawImage(image: art),
          0,
          true,
        );
        final painter = (frame as CustomPaint).painter!;
        expect(
          (ui.Canvas canvas) => painter.paint(canvas, const Size(20, 40)),
          paints
            ..drawImageRect(
              source: top,
              destination: const Rect.fromLTWH(0, 0, 20, 20),
            )
            ..drawImageRect(
              source: bottom,
              destination: const Rect.fromLTWH(0, 20, 20, 20),
            ),
        );
      }

      const left = Rect.fromLTWH(0, 0, 10, 10);
      const right = Rect.fromLTWH(10, 0, 10, 10);
      await choose(s.imageReaderWebtoon);
      expectStrip(left, right);
      await choose(s.readingFlowImageDisplay);
      await _tapInChapter(tester, find.text(s.readingFlowSplitReverse).last);
      await _tapInChapter(tester, find.text(s.apply));
      expectStrip(right, left);
      expect(_viewer(tester).options.splitWideReversed, isFalse);
    },
  );

  testWidgets(
    'a reversed split strip keeps its original page on mid-turn resize and reopen',
    (tester) async {
      final library = _Library([
        _image(0, 0, height: 3),
        _image(4, 0, width: 20, height: 10),
        _image(8, 0, height: 3),
      ]);
      Future<Book> openStrip({Book? saved}) => _open(
        tester,
        library,
        reopen: saved,
        imageMode: 'webtoon',
        imageOptions: const ReaderOptions(
          splitWideStrip: true,
          splitWideStripReversed: true,
          transitions: true,
        ),
      );
      void expectMiddlePage() {
        expect(_pages(tester).value, .5);
        expect(
          tester.getSemantics(find.byKey(const Key('reader-image-jump'))).value,
          _labels(tester).imageReaderPage(2, 3),
        );
      }

      final book = await openStrip();
      _pages(tester).onChangeEnd!(.5);
      await tester.pumpAndSettle();
      expectMiddlePage();
      final scroll = tester.widget<GridView>(find.byType(GridView)).controller!;
      final start = scroll.offset;
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(scroll.position.isScrollingNotifier.value, isTrue);
      expect(scroll.offset, greaterThan(start));
      expectMiddlePage();

      // One screen step stays on the split page. At twice the width the
      // old pixel destination would land on the preceding tall page.
      await tester.binding.setSurfaceSize(const Size(640, 320));
      await tester.pumpAndSettle();
      expectMiddlePage();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final saved = (await library.books()).single;
      expect((saved.progress * 3).floor(), 1);
      library.calls.clear();
      await openStrip(saved: saved);
      expectMiddlePage();
      expect(library.calls, contains((book.id, 0, 4, 'part-0')));
      expect(tester.takeException(), isNull);
    },
  );

  for (final strip in [false, true]) {
    testWidgets(
      '${strip ? 'Image-only strips' : 'Inline illustrations'} reserve space, skip distant requests and drop stale replies',
      (tester) async {
        final pending = Completer<Uint8List>();
        final library = _Library([for (var i = 0; i < 24; i++) _image(i, 0)])
          ..reply = () => pending.future;
        await _open(
          tester,
          library,
          text: strip ? '' : 'Mar',
          imageMode: strip ? 'webtoon' : 'ltr',
        );
        final controller = strip
            ? tester.widget<GridView>(find.byType(GridView)).controller!
            : tester
                  .widget<SingleChildScrollView>(
                    find.byKey(const Key('reader-scroll')),
                  )
                  .controller!;
        final position = controller.position;
        expect(position.maxScrollExtent, greaterThan(6000));
        final height = position.maxScrollExtent;
        expect(library.calls.map((call) => call.$3), [0, 1]);
        // Only inline illustrations have a chapter footer below the final art.
        position.jumpTo(
          strip ? height : height - position.viewportDimension * .4,
        );
        await tester.pumpAndSettle();
        expect(library.calls, hasLength(2));
        library.reply = () async => Uint8List.fromList(_png);
        pending.completeError(StateError('private body'));
        await tester.pumpAndSettle();
        // At the end of the strip, the final page gets priority.
        final order = strip ? [0, 1, 23, 22] : [0, 1, 22, 23];
        expect(library.calls.map((call) => call.$3), order);
        expect(bookImages(), findsNWidgets(2));
        expect(
          find.text(_labels(tester).chapterIllustrationUnavailable),
          findsNothing,
        );
        expect(position.maxScrollExtent, height);
        position.jumpTo(height);
        await tester.pumpAndSettle();
        expect(library.calls.map((call) => call.$3), order);
        expect(strip ? _pages(tester).value : _bar(tester).progress.value, 1);
      },
    );
  }

  testWidgets(
    'the failed position can retry offline and a late page cannot replace another chapter',
    (tester) async {
      final library = _Library([_image(7, 0)])
        ..reply = () async => throw StateError('private body');
      final book = await _open(
        tester,
        library,
        count: 2,
        language: 'ar',
        scale: 1.4,
      );
      final strings = _labels(tester);
      expect(find.text(strings.chapterIllustrationUnavailable), findsOneWidget);
      expect(find.textContaining('private body'), findsNothing);
      final pending = Completer<Uint8List>();
      library.reply = () => pending.future;
      await _tapRetry(tester, 1);
      library.reply = () async => Uint8List.fromList(_png);
      _viewer(tester).onBoundary(ReadingAction.forward);
      await tester.pumpAndSettle();
      expect(library.calls, [
        (book.id, 0, 7, 'part-0'),
        (book.id, 0, 7, 'part-0'),
        (book.id, 1, 7, 'part-1'),
      ]);
      expect(bookImages(), findsOneWidget);
      pending.completeError(StateError('private body'));
      await tester.pumpAndSettle();
      expect(find.text(strings.chapterIllustrationUnavailable), findsNothing);
      expect(bookImages(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an infinite stream keeps illustrated sections and loads pages as they come into view',
    (tester) async {
      final library = _Library([for (var i = 0; i < 4; i++) _image(i, 0)]);
      await _open(
        tester,
        library,
        text: 'Mar',
        count: 3,
        mode: ReadingMode.infinite,
      );
      expect(library.calls, isNotEmpty);
      expect(library.calls.every((call) => call.$2 == 0), isTrue);
      final position = tester
          .widget<CustomScrollView>(
            find
                .descendant(
                  of: find.byKey(const Key('reader-infinite')),
                  matching: find.byType(CustomScrollView),
                )
                .first,
          )
          .controller!
          .position;
      position.jumpTo(
        tester.getSize(find.byKey(const ValueKey('reader-stream-0'))).height +
            10,
      );
      await tester.pumpAndSettle();
      expect(_bar(tester).index, 1);
      expect(
        library.calls.any((call) => call.$2 == 1 && call.$4 == 'part-1'),
        isTrue,
      );
      expect(library.calls.any((call) => call.$2 == 2), isFalse);
    },
  );

  testWidgets(
    'a restored image-only page supports RTL, keyboard, scrubbing and finite progress',
    (tester) async {
      final library = _Library([_image(0, 0), _image(4, 0), _image(8, 0)]);
      final book = await _open(
        tester,
        library,
        mode: ReadingMode.paged,
        language: 'ar',
        imageMode: 'rtl',
        scale: 1.5,
        resume: .5,
      );
      final labels = _labels(tester);
      // The reader loads the restored page first and prefetches the next.
      expect(library.calls, [
        (book.id, 0, 4, 'part-0'),
        (book.id, 0, 8, 'part-0'),
      ]);
      expect(
        find.bySemanticsLabel(labels.chapterIllustration(2)),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(labels.imageReaderJump), findsOneWidget);
      expect(
        tester.getSemantics(find.byKey(const Key('reader-image-jump'))).value,
        labels.imageReaderPage(2, 3),
      );
      expect(
        _pages(tester).semanticFormatterCallback!(.5),
        labels.imageReaderPage(2, 3),
      );
      expect(_pages(tester).value, .5);
      expect(_prose(tester), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(library.calls.last.$3, 8);
      expect(_pages(tester).value, 1);
      _pages(tester).onChangeEnd!(0);
      await tester.pumpAndSettle();
      expect(library.calls.last.$3, 0);
      expect(_pages(tester).value, 0);
      await tester.fling(find.byType(PageView), const Offset(200, 0), 750);
      await tester.pumpAndSettle();
      expect(_pages(tester).value, .5);
      await tester.pump(const Duration(milliseconds: 500));
      expect((await library.books()).single.progress, .5);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'two images at a shared offset keep their own pages across reflow',
    (tester) async {
      final text = 'Mar 🌊luz';
      final library = _Library([
        _image(2, 6),
        _image(3, 6),
        _image(7, text.length),
      ]);
      await _open(tester, library, mode: ReadingMode.paged, text: text);
      expect(_prose(tester), ['Mar 🌊']);
      expect(library.calls, isEmpty);
      Future<void> next() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
      }

      await next();
      expect(library.calls.last.$3, 2);
      final first = _bar(tester).progress.value;
      await next();
      expect(library.calls.last.$3, 3);
      expect(_bar(tester).progress.value, greaterThan(first));
      await tester.binding.setSurfaceSize(const Size(640, 320));
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsLabel(_labels(tester).chapterIllustration(2)),
        findsOneWidget,
      );
      await next();
      expect(_prose(tester), ['luz']);
      await next();
      expect(library.calls.last.$3, 7);
      expect(_bar(tester).progress.value, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a covered chapter drops a pending response and retries after memory pressure',
    (tester) async {
      final pending = Completer<Uint8List>();
      final library = _Library([_image(0, 0)])..reply = () => pending.future;
      await _open(tester, library);
      final owner = Navigator.of(tester.element(find.byType(ReaderPage)));
      unawaited(
        owner.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
      );
      await tester.pumpAndSettle();
      pending.complete(Uint8List.fromList(_png));
      await tester.pumpAndSettle();
      expect(bookImages(skipOffstage: false), findsNothing);
      library.reply = () async => throw StateError('unavailable');
      owner.pop();
      await tester.pumpAndSettle();
      expect(library.calls, hasLength(2));
      expect(_retry(tester, 1), findsOneWidget);
      tester.binding.handleMemoryPressure();
      await tester.pumpAndSettle();
      expect(bookImages(), findsNothing);
      expect(library.calls, hasLength(2));
      library.reply = () async => Uint8List.fromList(_png);
      await _tapRetry(tester, 1);
      expect(library.calls, hasLength(3));
      expect(bookImages(), findsOneWidget);
      tester.binding.handleMemoryPressure();
      await tester.pumpAndSettle();
      expect(library.calls, hasLength(3));
      expect(bookImages(), findsOneWidget);
      expect(find.byType(ImageChapterViewer), findsOneWidget);
    },
  );

  testWidgets('the paged original notice works with narrow enlarged text', (
    tester,
  ) async {
    final library = _Library([_image(1, 0)], edited: 'Sola');
    await _open(
      tester,
      library,
      text: 'Sol',
      mode: ReadingMode.paged,
      scale: 1.75,
    );
    expect(library.calls, isEmpty);
    expect(_prose(tester), ['Sola']);
    await tapVisible(tester, find.text(_labels(tester).showOriginal));
    expect(find.byType(ReaderNavigationBar), findsOneWidget);
    expect(bookImages(), findsOneWidget);
    expect(library.calls, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a search anchor after consecutive pictures opens the exact text page',
    (tester) async {
      final library = _Library([_image(0, 0), _image(3, 6), _image(4, 6)]);
      await _open(
        tester,
        library,
        text: 'Mar 🌊luz',
        mode: ReadingMode.paged,
        focus: const TextRange(start: 6, end: 9),
      );
      final body = tester.widget<ChapterBody>(find.byType(ChapterBody));
      expect(body.text, 'luz');
      expect(body.focus, const TextRange(start: 0, end: 3));
      expect(body.focusStyle?.backgroundColor, isNotNull);
      expect(library.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed note request leaves the mixed scroll surface and its retry usable',
    (tester) async {
      final library = _Library([_image(1, 6)])..failNotes = true;
      await _open(tester, library, text: 'Mar 🌊luz');
      expect(tester.takeException(), isNull);
      expect(_prose(tester), ['Mar 🌊', 'luz']);
      final labels = _labels(tester);
      library.failNotes = false;
      await tester.tap(find.text(labels.noteRetry));
      await tester.pumpAndSettle();
      expect(find.text(labels.noteRetry), findsNothing);
      expect(find.byType(ReaderNavigationBar), findsOneWidget);
      expect(_prose(tester), ['Mar 🌊', 'luz']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unusual image proportions keep a bounded scroll range and an accessible retry',
    (tester) async {
      final library = _Library([
        _image(0, 0, width: 4096),
        _image(1, 0, height: 4096),
      ])..reply = () async => throw StateError('unavailable');
      await _open(tester, library, text: 'Mar', scale: 1.75);
      final labels = _labels(tester);
      final retry = find.ancestor(
        of: find.byTooltip(labels.readingFlowRetryImage(1)).first,
        matching: find.byType(IconButton),
      );
      expect(
        tester.getSize(retry).height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
      final position = tester
          .widget<SingleChildScrollView>(find.byKey(const Key('reader-scroll')))
          .controller!
          .position;
      expect(position.maxScrollExtent, lessThan(5000));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a mixed restart after changing text scale restores the exact picture',
    (tester) async {
      final library = _Library([_image(0, 0), _image(4, 0)]);
      await _open(
        tester,
        library,
        mode: ReadingMode.paged,
        text: 'Luz del puerto. ' * 200,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(library.calls.last.$3, 4);
      final second = _bar(tester).progress.value;
      expect(second, greaterThan(0));
      expect(second, lessThan(1));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final saved = (await library.books()).single;
      expect(saved.progress, second);
      library.calls.clear();
      await _open(
        tester,
        library,
        mode: ReadingMode.paged,
        reopen: saved,
        scale: 1.75,
      );
      expect(library.calls.map((call) => call.$3), [4]);
      expect(
        find.bySemanticsLabel(_labels(tester).chapterIllustration(2)),
        findsOneWidget,
      );
      expect(_bar(tester).progress.value, second);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(_prose(tester).single, startsWith('Luz del puerto.'));
      expect(_bar(tester).progress.value, greaterThan(second));
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(_bar(tester).progress.value, second);
    },
  );

  testWidgets(
    'a private retry cannot change the next chapter or the saved position',
    (tester) async {
      final library = _Library([_image(0, 0), _image(3, 0), _image(7, 0)]);
      await _open(
        tester,
        library,
        mode: ReadingMode.paged,
        count: 2,
        resume: .5,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final saved = (await library.books()).single;
      library.calls.clear();
      library.reply = () async => throw StateError('unavailable');
      await _open(
        tester,
        library,
        mode: ReadingMode.paged,
        reopen: saved,
        incognito: true,
        language: 'ar',
        scale: 1.5,
      );
      final pending = Completer<Uint8List>();
      library.reply = () => pending.future;
      await _tapRetry(tester, 2);
      expect(_pages(tester).value, .5);
      library.reply = () async => Uint8List.fromList(_png);
      _viewer(tester).onBoundary(ReadingAction.forward);
      await tester.pumpAndSettle();
      expect(_viewer(tester).pictures.index, 1);
      expect(_pages(tester).value, 0);
      expect(library.calls, [
        (saved.id, 0, 3, 'part-0'),
        (saved.id, 0, 7, 'part-0'),
        (saved.id, 0, 3, 'part-0'),
        (saved.id, 1, 0, 'part-1'),
      ]);
      pending.completeError(StateError('unavailable'));
      await tester.pumpAndSettle();
      expect(bookImages(), findsOneWidget);
      expect(_retry(tester, 2), findsNothing);
      _pages(tester).onChangeEnd!(1);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final unchanged = (await library.books()).single;
      expect((unchanged.chapter, unchanged.progress), (0, .5));
      expect(tester.takeException(), isNull);
    },
  );
}
