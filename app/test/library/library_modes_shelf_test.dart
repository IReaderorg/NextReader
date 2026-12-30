import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/domain/shelf/shelf_media.dart';
import 'package:omnira/features/library/domain/shelf/shelf_queries.dart';
import 'package:omnira/features/library/domain/shelf/shelf_view.dart';
import 'package:omnira/features/library/presentation/activity_page.dart';
import 'package:omnira/features/library/presentation/book_tile.dart';
import 'package:omnira/features/library/presentation/library_modes.dart';
import 'package:omnira/features/library/presentation/library_resume.dart';
import 'package:omnira/features/library/presentation/shelf.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/saved_media.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_illustrations.dart';
import 'package:omnira/features/sources/presentation/browse_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import '../shelf/shelf_workflow_test.dart' show protectedShelf;
import '../sources/fixtures.dart';
import '../support/category_rules_fixture.dart';

// The mode shelf must use its local, filtered page even when the old saved
// media sheet is available. No review, mutation or catalog call is needed.
class _Store extends Store implements SavedMediaStore {
  @override
  Future<SavedMediaReview?> reviewMedia(Source source, Uri book) =>
      fail('Unexpected media review');

  @override
  Future<SavedMedia> saveMedia(
    Source source,
    Uri book,
    SavedMediaReview review, {
    required bool Function() approved,
  }) => fail('Unexpected save');

  @override
  Future<SavedMediaPage> savedMedia({required String query, int? before}) =>
      fail('Expected a local mode query');

  @override
  Future<void> removeMedia(
    SavedMedia item, {
    required bool Function() approved,
  }) => fail('Unexpected removal');
}

LibraryMediaItem _row(int id, String title, {bool missing = false}) => (
  media: (
    id: id,
    sourceId: missing ? 'absent' : testSource.id,
    url: testSource.base.resolve('series/$id'),
    title: title,
    kind: 'series',
    hasPosition: true,
    positionRevision: 1,
  ),
  artwork: null,
  progress: .375,
  positionTitle: 'Part two',
  nextTitle: 'Part three',
);

class _Shelf extends PreviewLibrary implements LibraryMediaQueries {
  _Shelf({int? next, String? sourceId})
    : book = Book(
        id: 7,
        title: 'River',
        author: 'Author',
        count: 5,
        chapter: 1,
        progress: .5,
        lastRead: 50,
        isLocal: sourceId == null,
        sourceId: sourceId,
        nextChapter: next,
      ),
      super(empty: true);

  final Book book;
  final opened = <(int, int?)>[];
  final queries = <(String, String, int?, int)>[];
  final delayed = Completer<LibraryMediaPage>();

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) async => ShelfSnapshot(
    category: 0,
    libraryCount: 1,
    tabs: const [ShelfTab(id: 0, name: '', count: 1)],
    ids: [book.id],
    items: [book],
    resume: search == null ? book : null,
  );

  @override
  Future<LibraryMediaPage> queryLibraryMedia({
    required String mode,
    required String search,
    int? before,
    int limit = 24,
  }) async {
    queries.add((mode, search, before, limit));
    if (search == 'slow' || mode == 'latest') return delayed.future;
    if (search.isNotEmpty || before != null) {
      return (items: [_row(11, 'Orchid')], hasMore: false, resume: null);
    }
    final first = _row(91, 'Garden');
    return (
      items: [first, _row(63, 'Island', missing: true)],
      hasMore: true,
      resume: first,
    );
  }
}

class _OnlineVisits extends _Shelf {
  _OnlineVisits() : super(sourceId: testSource.id);

  @override
  Future<List<Book>> shelfPage(List<int> ids) async => [
    if (ids.contains(book.id)) book,
  ];

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async => [
    if (history && offset == 0)
      (
        bookId: book.id,
        index: 3,
        title: 'Earlier online chapter',
        time: 10.0,
        available: false,
        wasRead: false,
      ),
  ];
}

class _Visits extends _Store implements MediaHistoryStore {
  _Visits(String id)
    : row = (
        token: 'visit-1',
        sourceId: id,
        title: 'Waves',
        kind: 'comic',
        positionTitle: 'Summer',
        progress: .375,
        artwork: null,
      );
  final MediaVisit row;
  final queries = <bool>[];
  final opened = <String>[];
  final reviewed = <(String, bool)>[];
  final removed = <String>[];
  Completer<void>? pendingTarget;

  @override
  Future<MediaVisitPage> mediaVisits({
    required String search,
    required int limit,
    String? before,
    bool latest = false,
  }) async {
    queries.add(latest);
    expect(before, isNull);
    expect(search, isEmpty);
    if (latest) expect(limit, 1);
    return (items: [if (removed.isEmpty) row], hasMore: false);
  }

  @override
  Future<MediaVisitTarget> mediaVisitTarget(
    Source source,
    MediaVisit visit, {
    required bool Function() current,
    List<String> episodeKeys = const [],
  }) async {
    opened.add(visit.token);
    if (pendingTarget case final target?) await target.future;
    reviewed.add((source.id, current()));
    final catalog = TestCatalog();
    return (
      book: catalog.book.url,
      chapter: catalog.chapters.last.url,
      savedId: null,
      video: false,
      episodeIndex: null,
    );
  }

  @override
  Future<void> removeMediaVisit(
    MediaVisit visit, {
    required bool Function() approved,
  }) async {
    expect(approved(), isTrue);
    removed.add(visit.token);
  }
}

class _PageStore extends Store implements SelectedIllustratedSource {
  @override
  Never noSuchMethod(Invocation invocation) =>
      fail('History must not request a chapter or an image');
}

Future<SourceRegistry> _mount(
  WidgetTester tester,
  _Shelf library,
  ReadingPreferences settings, {
  String language = 'es',
  double scale = 1,
  Size size = const Size(480, 1100),
  bool history = false,
  SourceRegistry? installed,
}) async {
  // Match the MediaQuery orientation used to choose the saved column count.
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final services = AppServices.create(
    categoryRules: CategoryRulesFixture(library),
  );
  addTearDown(services.dispose);
  final registry = installed ?? SourceRegistry(_Store());
  if (installed == null) await registry.install([testSource], null);
  final downloads = SourceLibrary(
    library,
    registry,
    TestCatalog(),
    QueueProbe(),
  );
  addTearDown(downloads.dispose);
  final security = await protectedShelf();
  await tester.pumpWidget(
    AppServicesScope(
      services: services,
      child: SecurityScope(
        controller: security,
        child: ReadingScope(
          preferences: settings,
          child: DownloadScope(
            downloads: downloads,
            child: localizedFeature(
              Scaffold(
                body: ListenableBuilder(
                  listenable: settings,
                  builder: (_, _) => history
                      ? ActivityPage(
                          library: library,
                          history: true,
                          onSave: (_, _, _, {existing}) async =>
                              fail('A visit must not save a book'),
                          books: [library.book],
                          open: (book, chapter) async {
                            library.opened.add((book.id, chapter));
                          },
                          onChanged: () {},
                          onRefresh: () async {},
                        )
                      : LibraryShelf(
                          library: library,
                          settings: settings,
                          open: (book, chapter) async {
                            library.opened.add((book.id, chapter));
                          },
                          onImport: () {},
                          onSources: () {},
                          onRefresh: () async {},
                        ),
                ),
              ),
              language: language,
              scale: scale,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return registry;
}

ReadingPreferences _preferences([SharedPreferences? store]) {
  final settings = ReadingPreferences(store);
  addTearDown(settings.dispose);
  return settings;
}

Finder _tile(String title) =>
    find.byWidgetPredicate((w) => w is BookTile && w.title == title);

Finder _tab(String label) => find.descendant(
  of: find.byType(LibraryModeTabs),
  matching: find.text(label),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
  });

  testWidgets(
    'online manhwa history reopens the visited chapter only while enabled',
    (tester) async {
      final library = _OnlineVisits();
      final registry = SourceRegistry(_PageStore());
      await registry.install([
        Source(
          id: testSource.id,
          name: testSource.name,
          base: testSource.base,
          sha256: testSource.sha256,
          language: 'ko',
          version: 1,
          supportedTypes: const ['manhwa'],
        ),
      ], null);
      await _mount(
        tester,
        library,
        _preferences(),
        history: true,
        installed: registry,
      );
      final s = tester.element(find.byType(ActivityPage)).l10n;
      await tapVisible(tester, find.byTooltip(s.resume));
      expect(library.opened, [(library.book.id, 3)]);
      await resumeLastVisit(
        tester.element(find.byType(ActivityPage)),
        library: library,
        current: () => true,
        open: (book, chapter) async => library.opened.add((book.id, chapter)),
        onMediaReturn: () => fail('An online chapter is not a saved media ID'),
      );
      expect(library.opened, [(library.book.id, 3), (library.book.id, 3)]);
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(find.byTooltip(s.resume), findsNothing);
      await tapVisible(tester, find.text('Earlier online chapter'));
      expect(library.opened.last, (library.book.id, null));
    },
  );

  testWidgets(
    'History shortcut discards a late visit and offers the current work for review',
    (tester) async {
      final settings = _preferences();
      final library = _Shelf();
      await _mount(tester, library, settings, history: true);
      final context = tester.element(find.byType(ActivityPage));
      final s = context.l10n;
      var returns = 0;
      Future<void> resume() => resumeLastVisit(
        context,
        library: library,
        current: () => true,
        open: (_, _) async => fail('No chapter should open'),
        onMediaReturn: () => returns++,
      );
      final stale = resume();
      expect(library.queries.last, ('latest', '', null, 1));
      await settings.update(incognito: true);
      library.delayed.complete((
        items: [_row(63, 'Island', missing: true)],
        hasMore: false,
        resume: null,
      ));
      await stale;
      await tester.pumpAndSettle();
      expect(find.text(s.savedMediaMissing), findsNothing);
      expect(returns, 0);
      await settings.update(incognito: false);
      await tester.pumpAndSettle();
      final active = resume();
      await tester.pumpAndSettle();
      expect(find.text(s.savedMediaMissing), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await active;
      expect(returns, 1);
    },
  );

  testWidgets(
    'a History lookup cannot outlive a round trip through private mode',
    (tester) async {
      final settings = _preferences();
      final library = _Shelf();
      await _mount(tester, library, settings, history: true);
      final context = tester.element(find.byType(ActivityPage));
      final s = context.l10n;
      final pending = resumeLastVisit(
        context,
        library: library,
        current: () => true,
        open: (_, _) async => fail('No chapter should open'),
        onMediaReturn: () =>
            fail('The retired lookup must not refresh History'),
      );
      expect(library.queries.last, ('latest', '', null, 1));
      await settings.update(incognito: true);
      await tester.pumpAndSettle();
      await settings.update(incognito: false);
      await tester.pumpAndSettle();
      library.delayed.complete((
        items: [_row(63, 'Island', missing: true)],
        hasMore: false,
        resume: null,
      ));
      await tester.pumpAndSettle();
      expect(find.text(s.savedMediaMissing), findsNothing);
      await pending;
    },
  );

  testWidgets(
    'a pending History tile retires even between private mode frames',
    (tester) async {
      final store = _Visits(testSource.id);
      final installed = SourceRegistry(store);
      await installed.install([testSource], null);
      final settings = _preferences();
      await _mount(
        tester,
        _Shelf(),
        settings,
        history: true,
        installed: installed,
      );
      final s = tester.element(find.byType(ActivityPage)).l10n;
      final target = store.pendingTarget = Completer<void>();
      await tapVisible(tester, _tile('Waves'));
      await tester.pump();
      expect(store.opened, [store.row.token]);
      await settings.update(incognito: true);
      await settings.update(incognito: false);
      target.complete();
      await tester.pumpAndSettle();
      expect(store.reviewed, [(testSource.id, false)]);
      expect(find.text(s.activityRemove), findsNothing);
      expect(find.text(s.continueReading), findsNothing);

      store.pendingTarget = null;
      await tapVisible(tester, _tile('Waves'));
      await tester.pumpAndSettle();
      expect(store.reviewed.last, (testSource.id, true));
      expect(find.text(s.continueReading), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(store.removed, isEmpty);
    },
  );

  testWidgets('latest unsaved visit reviews only its exact catalog chapter', (
    tester,
  ) async {
    final store = _Visits(testSource.id);
    final installed = SourceRegistry(store);
    await installed.install([testSource], null);
    final library = _Shelf();
    await _mount(
      tester,
      library,
      _preferences(),
      history: true,
      installed: installed,
    );
    final context = tester.element(find.byType(ActivityPage));
    final s = context.l10n;
    expect(_tile('Waves'), findsOneWidget);
    expect(store.opened, isEmpty);
    expect(library.queries, isEmpty);
    var returns = 0;
    final opened = resumeLastVisit(
      context,
      library: library,
      current: () => true,
      open: (_, _) async => fail('No book should open'),
      onSave: (_, _, _, {existing}) async => fail('No save was requested'),
      onMediaReturn: () => returns++,
    );
    await tester.pumpAndSettle();
    expect(store.queries.last, isTrue);
    expect(store.opened, [store.row.token]);
    expect(find.text(s.sourceDiscoverSelected), findsNothing);
    expect(store.reviewed, [(testSource.id, true)]);
    await tapVisible(tester, find.text(s.continueReading));
    await tester.pumpAndSettle();
    expect(store.reviewed, [(testSource.id, true), (testSource.id, true)]);
    expect(store.opened, [store.row.token, store.row.token]);
    final selected = find.widgetWithText(ListTile, s.sourceDiscoverSelected);
    expect(
      find.descendant(of: selected, matching: find.text('Summer')),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await opened;
    expect(returns, 1);
    expect(store.removed, isEmpty);
    expect(library.opened, isEmpty);
  });

  testWidgets(
    'unavailable unsaved history hides in private and removes only on approval',
    (tester) async {
      final store = _Visits('absent');
      final settings = _preferences();
      final library = _Shelf();
      await _mount(
        tester,
        library,
        settings,
        history: true,
        installed: SourceRegistry(store),
      );
      final s = tester.element(find.byType(ActivityPage)).l10n;
      expect(_tile('Waves'), findsOneWidget);
      final queries = store.queries.length;
      await settings.update(incognito: true);
      await tester.pumpAndSettle();
      expect(_tile('Waves'), findsNothing);
      expect(store.queries, hasLength(queries));
      await settings.update(incognito: false);
      await tester.pumpAndSettle();
      for (final confirm in [false, true]) {
        await tapVisible(tester, _tile('Waves'));
        await tester.pumpAndSettle();
        expect(find.text(s.savedMediaMissing), findsOneWidget);
        expect(find.text(s.savedMediaRemove), findsNothing);
        await tapVisible(tester, find.text(s.activityRemove));
        await tester.pumpAndSettle();
        expect(find.text(s.activityRemoveDetail('Waves')), findsOneWidget);
        expect(store.removed, isEmpty);
        if (confirm) {
          await tapVisible(tester, find.text(s.remove));
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
      }
      expect(_tile('Waves'), findsNothing);
      expect(store.removed, [store.row.token]);
      expect(store.opened, isEmpty);
      expect(library.queries, isEmpty);
    },
  );

  testWidgets(
    'media-only history pages locally, disappears in private and reopens fresh',
    (tester) async {
      final settings = _preferences();
      final library = _Shelf();
      await _mount(tester, library, settings, history: true);
      final s = tester.element(find.byType(ActivityPage)).l10n;
      expect(library.queries, [('history', '', null, 24)]);
      expect(_tile('Garden'), findsOneWidget);
      expect(find.text(s.activityNoHistory), findsNothing);
      expect(find.byType(LibraryResume), findsNothing);
      await tapVisible(tester, find.byTooltip(s.nextPage));
      await tester.pumpAndSettle();
      expect(library.queries.last, ('history', '', 63, 24));
      expect(_tile('Orchid'), findsOneWidget);
      await settings.update(incognito: true);
      await tester.pumpAndSettle();
      expect(_tile('Orchid'), findsNothing);
      expect(library.queries, hasLength(2));
      await settings.update(incognito: false);
      await tester.pumpAndSettle();
      expect(library.queries.last, ('history', '', null, 24));
      expect(_tile('Garden'), findsOneWidget);
    },
  );

  testWidgets(
    'local search scopes saved media before paging in visible modes',
    (tester) async {
      final settings = _preferences();
      await settings.saveLibraryModes(
        LibraryModes(
          enabled: true,
          initial: LibraryMode.novels,
          visible: const [LibraryMode.novels, LibraryMode.series],
        ),
      );
      final library = _Shelf();
      await _mount(tester, library, settings, language: 'ar', scale: 1.5);
      final context = tester.element(find.byType(LibraryShelf));
      final s = context.l10n;
      unawaited(
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => BrowsePage.global(
              onSave: (_, _, _, {existing}) async => fail('Unexpected save'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Orchid');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(library.queries.last, ('universal', 'Orchid', null, 8));
      expect(_tile('River'), findsOneWidget);
      expect(find.text(s.libraryModesMovies), findsNothing);
      await tapVisible(
        tester,
        find.widgetWithText(ChoiceChip, s.libraryModesSeries),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(library.queries.last, ('series', 'Orchid', null, 24));
      expect(_tile('River'), findsNothing);
      expect(_tile('Orchid'), findsOneWidget);
      await tapVisible(tester, find.widgetWithText(ChoiceChip, s.all));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(library.queries.last, ('universal', 'Orchid', null, 8));
      expect(_tile('River'), findsOneWidget);
      expect(settings.libraryModes.initial, LibraryMode.novels);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'only Apply enables custom tabs and a tab tap leaves the default intact',
    (tester) async {
      final store = await SharedPreferences.getInstance();
      final settings = _preferences(store);
      final library = _Shelf();
      await _mount(tester, library, settings, size: const Size(520, 1500));
      final s = tester.element(find.byType(LibraryShelf)).l10n;
      final tabs = find.byType(LibraryModeTabs);
      expect(tabs, findsNothing);
      expect(_tile('River'), findsOneWidget);
      expect(library.queries, isEmpty);

      Future<void> enable() async {
        await tapVisible(tester, find.byTooltip(s.moreOptions));
        await tapVisible(tester, find.text(s.libraryModes));
        await tapVisible(tester, find.text(s.libraryModesEnable));
      }

      await enable();
      await tapVisible(tester, find.text(s.cancel));
      expect(_preferences(store).libraryModes.enabled, isFalse);
      expect(tabs, findsNothing);
      expect(library.queries, isEmpty);

      await enable();
      for (final mode in [
        LibraryMode.manga,
        LibraryMode.movies,
        LibraryMode.series,
        LibraryMode.audio,
      ]) {
        await tapVisible(
          tester,
          find.widgetWithText(FilterChip, mode.title(s)),
        );
      }
      await tapVisible(
        tester,
        find.widgetWithText(ChoiceChip, s.libraryModesNovels).first,
      );
      await tapVisible(tester, find.text(s.apply));
      const selected = [LibraryMode.universal, LibraryMode.novels];
      expect(tester.widget<LibraryModeTabs>(tabs).modes, selected);
      expect(tester.widget<LibraryModeTabs>(tabs).selected, LibraryMode.novels);
      expect(library.queries, isEmpty);
      await tapVisible(tester, _tab(s.libraryModesUniversal));
      expect(
        tester.widget<LibraryModeTabs>(tabs).selected,
        LibraryMode.universal,
      );
      expect(library.queries.last, ('universal', '', null, 8));
      expect(_tile('Garden'), findsOneWidget);
      expect(_tile('River'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      final reopened = _Shelf();
      await _mount(tester, reopened, _preferences(store));
      expect(tester.widget<LibraryModeTabs>(tabs).modes, selected);
      expect(tester.widget<LibraryModeTabs>(tabs).selected, LibraryMode.novels);
      expect(reopened.queries, isEmpty);
    },
  );

  testWidgets(
    'restored per-mode grid, details and resume honor the resolved chapter',
    (tester) async {
      final store = await SharedPreferences.getInstance();
      await _preferences(store).saveLibraryModes(
        LibraryModes(
          enabled: true,
          initial: LibraryMode.novels,
          visible: const [LibraryMode.novels, LibraryMode.series],
          styles: const {
            LibraryMode.novels: LibraryStyle(
              layout: ShelfLayout.comfortable,
              columns: 2,
              landscapeColumns: 4,
              aspect: LibraryAspect.square,
            ),
            LibraryMode.series: LibraryStyle(
              layout: ShelfLayout.list,
              progress: false,
              metadata: false,
              source: false,
              resume: false,
            ),
          },
        ),
      );
      final library = _Shelf(next: 4);
      await _mount(tester, library, _preferences(store));
      BuildContext shelf() => tester.element(find.byType(LibraryShelf));
      final s = shelf().l10n;
      expect(MediaQuery.orientationOf(shelf()), Orientation.portrait);
      int columns() =>
          (tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate
                  as SliverGridDelegateWithFixedCrossAxisCount)
              .crossAxisCount;
      expect(columns(), 2);
      final book = tester.widget<BookTile>(_tile('River'));
      expect(book.layout, ShelfLayout.comfortable);
      expect(book.coverRatio, 1);
      expect(book.author, contains('Author'));
      expect(book.author, contains(s.bookLocal));
      expect(book.progress, closeTo(.3, .0001));
      expect(
        tester.widget<LibraryResume>(find.byType(LibraryResume)).progress,
        book.progress,
      );
      await tapVisible(tester, find.text(s.continueReading));
      await tapVisible(tester, find.text(s.nextChapter));
      expect(library.opened, [(7, 1), (7, 4)]);
      tester.view.physicalSize = const Size(900, 560);
      await tester.pumpAndSettle();
      expect(MediaQuery.orientationOf(shelf()), Orientation.landscape);
      expect(columns(), 4);
      final current = tester.getRect(find.text(s.continueReading));
      final next = tester.getRect(find.text(s.nextChapter));
      expect(next.left, greaterThan(current.right));
      await tapVisible(tester, find.text(s.nextChapter));
      expect(library.opened, [(7, 1), (7, 4), (7, 4)]);

      await tapVisible(tester, _tab(s.libraryModesSeries));
      final series = tester.widget<BookTile>(_tile('Garden'));
      expect(series.layout, ShelfLayout.list);
      expect(series.author, isEmpty);
      expect(series.progress, isNull);
      expect(find.byType(LibraryResume), findsNothing);
      final missing = tester.widget<BookTile>(_tile('Island'));
      expect(missing.author, s.savedMediaUnavailable);
      expect(missing.onTap, isNull);
      await tapVisible(tester, _tab(s.libraryModesNovels));
      expect(columns(), 4);
      expect(tester.widget<BookTile>(_tile('River')).progress, book.progress);
      expect(find.text(s.nextChapter), findsOneWidget);
    },
  );

  testWidgets('large Arabic media rail keeps wide art and independent paging', (
    tester,
  ) async {
    final settings = _preferences();
    await settings.saveLibraryModes(
      LibraryModes(
        enabled: true,
        visible: const [LibraryMode.universal],
        styles: const {LibraryMode.universal: LibraryStyle(resume: false)},
      ),
    );
    final library = _Shelf();
    await _mount(
      tester,
      library,
      settings,
      language: 'ar',
      scale: 1.6,
      size: const Size(320, 1000),
    );
    final s = tester.element(find.byType(LibraryShelf)).l10n;
    final frame = find
        .descendant(of: _tile('Garden'), matching: find.byType(AspectRatio))
        .first;
    final size = tester.getSize(frame);
    expect(size.aspectRatio, closeTo(16 / 9, .001));
    expect(size.width, lessThan(300));
    expect(library.queries, [('universal', '', null, 8)]);
    await tapVisible(tester, find.byTooltip(s.nextPage));
    expect(library.queries.last, ('universal', '', 63, 8));
    expect(_tile('Orchid'), findsOneWidget);
    expect(_tile('River'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('two taps before the next frame move the series cursor once', (
    tester,
  ) async {
    final settings = _preferences();
    await settings.saveLibraryModes(
      LibraryModes(
        enabled: true,
        initial: LibraryMode.series,
        visible: const [LibraryMode.series],
        styles: const {
          LibraryMode.series: LibraryStyle(layout: ShelfLayout.list),
        },
      ),
    );
    final library = _Shelf();
    await _mount(tester, library, settings);
    final s = tester.element(find.byType(LibraryShelf)).l10n;

    Future<void> tapTwice(String tooltip) async {
      final target = find.byTooltip(tooltip);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      final oldAction = tooltip == s.nextPage
          ? tester.widget<LibraryResume>(find.byType(LibraryResume)).onOpen
          : tester.widget<BookTile>(_tile('Orchid')).onTap!;
      await tester.tap(target);
      await tester.tap(target);
      // The old tile and resume controls still exist until the next frame.
      oldAction();
      await tester.pumpAndSettle();
      expect(
        ModalRoute.isCurrentOf(tester.element(find.byType(LibraryShelf))),
        isTrue,
      );
    }

    await tapTwice(s.nextPage);
    expect(find.text(s.savedMediaPage(2)), findsOneWidget);
    expect(_tile('Orchid'), findsOneWidget);
    await tapTwice(s.imageReaderPrevious);
    expect(find.text(s.savedMediaPage(1)), findsOneWidget);
    expect(_tile('Garden'), findsOneWidget);
    expect(library.queries, [
      ('series', '', null, 24),
      ('series', '', 63, 24),
      ('series', '', null, 24),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'series pages use the last local ID and search restarts at the first cursor',
    (tester) async {
      final settings = _preferences();
      await settings.saveLibraryModes(
        LibraryModes(
          enabled: true,
          initial: LibraryMode.series,
          visible: const [LibraryMode.series],
          styles: const {
            LibraryMode.series: LibraryStyle(layout: ShelfLayout.list),
          },
        ),
      );
      final library = _Shelf();
      final registry = await _mount(tester, library, settings);
      final s = tester.element(find.byType(LibraryShelf)).l10n;
      expect(library.queries, [('series', '', null, 24)]);
      final first = tester.widget<BookTile>(_tile('Garden'));
      expect(first.progress, .375);
      expect(first.author, contains(testSource.name));
      expect(first.author, contains('Part two'));
      expect(first.onTap, isNotNull);
      expect(find.text(s.libraryModesNextEpisode), findsOneWidget);
      expect(find.text('Part three'), findsOneWidget);
      expect(
        tester.widget<LibraryResume>(find.byType(LibraryResume)).onNextChapter,
        isNull,
      );
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(tester.widget<BookTile>(_tile('Garden')).onTap, isNull);
      expect(find.byType(LibraryResume), findsNothing);
      expect(library.queries, hasLength(1));

      await tapVisible(tester, find.byTooltip(s.nextPage));
      expect(library.queries.last, ('series', '', 63, 24));
      expect(tester.takeException(), isNull);
      expect(find.text(s.savedMediaPage(2)), findsOneWidget);
      expect(_tile('Garden'), findsNothing);
      expect(_tile('Orchid'), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.imageReaderPrevious));
      expect(library.queries.last, ('series', '', null, 24));
      expect(_tile('Garden'), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.nextPage));
      await tapVisible(tester, find.byTooltip(s.savedMediaSearch));
      await tester.enterText(find.byType(TextField), 'Orchid');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(library.queries.last, ('series', 'Orchid', null, 24));
      expect(_tile('Orchid'), findsOneWidget);
      expect(find.text(s.savedMediaPage(2)), findsNothing);
      expect(library.opened, isEmpty);
    },
  );

  testWidgets(
    'large Arabic shelf hides pending private results and never guesses a chapter',
    (tester) async {
      final settings = _preferences();
      await settings.saveLibraryModes(
        LibraryModes(
          enabled: true,
          initial: LibraryMode.novels,
          visible: const [LibraryMode.novels, LibraryMode.series],
          styles: const {
            LibraryMode.novels: LibraryStyle(layout: ShelfLayout.comfortable),
          },
        ),
      );
      final library = _Shelf();
      await _mount(
        tester,
        library,
        settings,
        language: 'ar',
        scale: 1.6,
        size: const Size(320, 850),
      );
      final context = tester.element(find.byType(LibraryShelf));
      final s = context.l10n;
      expect(Directionality.of(context), TextDirection.rtl);
      expect(tester.widget<BookTile>(_tile('River')).layout, ShelfLayout.list);
      expect(find.text(s.nextChapter), findsNothing);
      await tapVisible(tester, find.text(s.continueReading));
      expect(library.opened, [(7, 1)]);
      await tapVisible(tester, _tab(s.libraryModesSeries));
      await tapVisible(tester, find.byTooltip(s.savedMediaSearch));
      await tester.enterText(find.byType(TextField), 'slow');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(library.queries.last, ('series', 'slow', null, 24));
      final count = library.queries.length;
      await settings.update(incognito: true);
      final lateItem = _row(17, 'Private result');
      library.delayed.complete((
        items: [lateItem],
        hasMore: false,
        resume: lateItem,
      ));
      await tester.pumpAndSettle();
      expect(library.queries, hasLength(count));
      expect(_tab(s.libraryModesSeries), findsNothing);
      expect(find.textContaining('Private result'), findsNothing);
      expect(find.byType(LibraryResume), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
