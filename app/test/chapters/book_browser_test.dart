import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/book_web_view.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../security/session_case.dart' show TestVault, TestVerifier;
import 'fixtures.dart';

const _origin = 'https://books.invalid';
final _linked = (
  book: (
    title: 'Linked fixture',
    author: 'Writer',
    url: Uri.parse('$_origin/fixture'),
  ),
  genres: null,
  publicationStatus: null,
  summary: 'Synthetic synopsis',
  chapters: [
    (title: 'Part one', uploadedAtMs: null, url: Uri.parse('$_origin/part')),
  ],
);

const _preview = (
  receipt: 'private-test-receipt',
  title: 'Reviewed fixture',
  author: 'Other writer',
  publicationStatus: 2,
  chapterCount: 34,
);

BookWebStatus _status({
  String? page = 'page-a',
  String origin = _origin,
  String approved = _origin,
  bool loading = false,
  Set<BookPageAction> actions = const {
    BookPageAction.details,
    BookPageAction.chapters,
  },
}) => (
  currentOrigin: origin,
  approvedOrigin: approved,
  pageId: page,
  loading: loading,
  progress: loading ? .45 : null,
  canBack: true,
  canForward: true,
  actions: actions,
);

class _Web extends ValueNotifier<BookWebStatus> implements BookWebView {
  _Web() : super(_status());

  final commands = <BookWebCommand>[];
  final prepared = <(BookPageAction, String)>[];
  final applied = <(BookPageAction, String, String)>[];
  final discarded = <String>[];
  final opened = <BookPageTarget>[];
  Completer<BookWebView>? opening;
  Completer<BookPageReview>? pending;
  Completer<void>? saving;
  Object? applyFailure;
  Object? failure;
  int closed = 0;
  int builds = 0;

  Future<BookWebView> open(BookPageTarget target) async {
    opened.add(target);
    if (opening case final wait?) return wait.future;
    return this;
  }

  @override
  Widget build(BuildContext context) {
    builds++;
    return const Center(child: Text('Synthetic browser'));
  }

  @override
  Future<void> navigate(BookWebCommand command) async => commands.add(command);

  @override
  Future<BookPageReview> prepare(BookPageAction action, String pageId) async {
    prepared.add((action, pageId));
    if (failure case final problem?) throw problem;
    if (pending case final wait?) return wait.future;
    return _preview;
  }

  @override
  Future<void> apply(
    BookPageAction action,
    String pageId,
    String receipt,
  ) async {
    applied.add((action, pageId, receipt));
    if (applyFailure case final reason?) throw reason;
    await saving?.future;
  }

  @override
  Future<void> discard(String receipt) async => discarded.add(receipt);

  @override
  void dispose() {
    closed++;
    super.dispose();
  }
}

class _StaticPage extends _Web implements BookSnapshotView {}

class _Sites extends Store implements SourceBookSiteAccess {
  _Sites({this.coverOnly = false, this.language = false});

  final bool coverOnly;
  final bool language;
  late final source = Source(
    id: 'fixture',
    name: 'Fixture',
    base: Uri.parse(coverOnly ? 'https://catalog.invalid/' : '$_origin/'),
    coverOrigins: coverOnly ? const [_origin] : const [],
    language: 'en',
    version: 3,
  );
  final visits = <(Source, BookPageTarget)>[];
  final closed = Completer<void>();
  Completer<SiteVisit>? pending;
  SourceFailure? failure;
  bool enabled = true;

  @override
  Future<List<InstalledSource>> load() async => [
    InstalledSource(source, null, enabled),
  ];

  @override
  Future<SiteVisit> visitBookSite(
    Source source,
    BookPageTarget target, {
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  }) async {
    expect(current(), isTrue);
    visits.add((source, target));
    if (failure case final error?) throw error;
    final wait = pending;
    if (wait == null) return SiteVisit.completed;
    final watch = changes.listen((_) {
      if (!current() && !closed.isCompleted) closed.complete();
    });
    try {
      return await wait.future;
    } finally {
      await watch.cancel();
    }
  }
}

class _Books extends ChapterLibrary {
  final requested = <List<int>>[];

  @override
  Future<List<Book>> shelfPage(List<int> ids) {
    requested.add(ids);
    return super.shelfPage(ids);
  }
}

Future<Finder> _websiteAction(WidgetTester tester) async {
  final labels = tester.element(find.byType(BookPage)).l10n;
  await press(tester, find.byTooltip(labels.bookActions));
  expect(find.text(labels.bookActions), findsOneWidget);
  return find.widgetWithText(ListTile, labels.bookWebsite);
}

Future<
  ({SecurityController lock, _Books books, ValueNotifier<AppServices> owner})
>
_launch(
  WidgetTester tester,
  _Web web, {
  bool narrow = false,
  _Sites? sites,
}) async {
  final books = _Books();
  final url = sites == null
      ? _linked.book.url
      : Uri.parse(
          sites.language
              ? '$_origin/title/fixture?lang=es'
              : '$_origin/title/fixture',
        );
  final book = await books.linkSource('fixture', (
    book: (title: _linked.book.title, author: _linked.book.author, url: url),
    genres: null,
    publicationStatus: null,
    summary: _linked.summary,
    chapters: _linked.chapters,
  ));
  final preview = web is BookSnapshotView;
  final services = AppServices.create(
    openBookWebView: preview ? null : web.open,
    openBookPreview: preview ? web.open : null,
  );
  final owner = ValueNotifier(services);
  final downloads = SourceLibrary(
    books,
    SourceRegistry(sites ?? Store()),
    TestCatalog(),
    QueueProbe(),
  );
  final lock = SecurityController(
    AppLock(TestVault(), TestVerifier()),
    protect: (_) async => true,
    authenticate: (_) async => false,
    supportsDevice: () async => false,
  );
  await lock.load();
  final settings = ReadingPreferences(null);
  final size = narrow ? const Size(320, 720) : const Size(480, 960);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(services.dispose);
  addTearDown(owner.dispose);
  addTearDown(downloads.dispose);
  addTearDown(lock.dispose);
  addTearDown(settings.dispose);

  await tester.pumpWidget(
    ValueListenableBuilder(
      valueListenable: owner,
      builder: (context, services, child) =>
          AppServicesScope(services: services, child: child!),
      child: SecurityScope(
        controller: lock,
        child: DownloadScope(
          downloads: downloads,
          child: MaterialApp(
            locale: Locale(narrow ? 'ar' : 'en'),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            theme: ReaderDesign.theme(
              narrow ? Palette.ink : Palette.night,
              Brightness.dark,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                size: size,
                textScaler: TextScaler.linear(narrow ? 1.8 : 1),
                disableAnimations: narrow,
              ),
              child: child!,
            ),
            home: BookPage(book: book, library: books, settings: settings),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(web.opened, isEmpty);
  final website = await _websiteAction(tester);
  expect(website, findsOneWidget);
  expect(
    find.descendant(of: website, matching: find.byIcon(Icons.public_rounded)),
    findsOneWidget,
  );
  final labels = tester.element(find.byType(BookPage)).l10n;
  if (sites?.language == true) {
    expect(find.text(labels.bookWebLoadPreview), findsNothing);
  }
  final action = preview && sites == null
      ? find.widgetWithText(ListTile, labels.bookWebLoadPreview)
      : website;
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
  if (web.opening == null && sites?.pending == null) {
    await tester.pumpAndSettle();
  }
  final target = (
    bookId: book.id,
    revision: 0,
    sourceId: 'fixture',
    bookUrl: url,
  );
  if (sites == null) {
    expect(web.opened, [target]);
  } else {
    expect(web.opened, isEmpty);
    expect(sites.visits, [
      if (sites.enabled && !sites.coverOnly) (sites.source, target),
    ]);
  }
  return (lock: lock, books: books, owner: owner);
}

Future<void> _menu(WidgetTester tester) =>
    press(tester, find.byTooltip('Fetch Actions'));

void main() {
  testWidgets(
    'the live website keeps the exact book and never applies a preview',
    (tester) async {
      final sites = _Sites();
      final preview = _StaticPage();
      final state = await _launch(tester, preview, sites: sites);
      expect(find.byType(BookPage), findsOneWidget);
      expect(preview.prepared, isEmpty);
      expect(preview.applied, isEmpty);
      expect(state.books.edits, isEmpty);
      expect(state.books.requested, isEmpty);
      final labels = tester.element(find.byType(BookPage)).l10n;
      await _websiteAction(tester);
      final fetch = find.widgetWithText(ListTile, labels.bookWebLoadPreview);
      await tester.ensureVisible(fetch);
      await press(tester, fetch);
      expect(preview.opened.single, sites.visits.single.$2);
      expect(preview.applied, isEmpty);
    },
  );

  testWidgets('a disabled source cannot silently substitute its preview', (
    tester,
  ) async {
    final sites = _Sites()..enabled = false;
    await _launch(tester, _StaticPage(), sites: sites);
    final labels = tester.element(find.byType(Scaffold).first).l10n;
    expect(find.text(labels.downloadUnavailable), findsOneWidget);
    expect(find.text(labels.bookWebSnapshot), findsNothing);
  });

  testWidgets('a live visit keeps the linked language and complete path', (
    tester,
  ) async {
    final sites = _Sites(language: true);
    await _launch(tester, _StaticPage(), sites: sites, narrow: true);
    expect(
      sites.visits.single.$2.bookUrl.toString(),
      '$_origin/title/fixture?lang=es',
    );
    expect(find.byType(BookPage), findsOneWidget);
  });

  testWidgets('a cover-only origin cannot launch the linked book site', (
    tester,
  ) async {
    final sites = _Sites(coverOnly: true);
    await _launch(tester, _StaticPage(), sites: sites);
    final labels = tester.element(find.byType(Scaffold).first).l10n;
    expect(find.text(labels.safeSourceOrigin), findsOneWidget);
    expect(sites.visits, isEmpty);
  });

  testWidgets('a rejected book revision does not fall back to another URL', (
    tester,
  ) async {
    final sites = _Sites()..failure = const SourceFailure(SourceIssue.changed);
    final preview = _StaticPage();
    await _launch(tester, preview, sites: sites);
    expect(find.text('Synthetic browser'), findsNothing);
    expect(preview.applied, isEmpty);
    expect(sites.visits, hasLength(1));
  });

  testWidgets('Back cancels a pending website without closing the book', (
    tester,
  ) async {
    final sites = _Sites()..pending = Completer<SiteVisit>();
    final preview = _StaticPage();
    await _launch(tester, preview, sites: sites);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sites.closed.isCompleted, isTrue);
    sites.pending!.complete(SiteVisit.nativeBrowser);
    await tester.pumpAndSettle();
    expect(find.byType(BookPage), findsOneWidget);
    expect(preview.opened, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabling the source retires its pending website', (
    tester,
  ) async {
    final sites = _Sites()..pending = Completer<SiteVisit>();
    final preview = _StaticPage();
    await _launch(tester, preview, sites: sites);
    final page = tester.element(find.byType(Scaffold).first);
    final labels = page.l10n;
    await DownloadScope.of(page).registry.enable(sites.source.id, false);
    await tester.pumpAndSettle();
    expect(sites.closed.isCompleted, isTrue);
    sites.pending!.complete(SiteVisit.nativeBrowser);
    await tester.pumpAndSettle();
    expect(find.text(labels.bookWebClosed), findsOneWidget);
    expect(preview.opened, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a revoked source retires its page immediately and the title appears once',
    (tester) async {
      final web = _StaticPage()
        ..applyFailure = const SourceFailure(SourceIssue.pageUnavailable)
        ..pending = (Completer<BookPageReview>()
          ..complete((
            receipt: 'review',
            publicationStatus: null,
            title: _linked.book.title,
            author: 'Writer',
            chapterCount: 2,
          )));
      await _launch(tester, web);
      await _menu(tester);
      await press(tester, find.text('Fetch All Chapters'));
      expect(find.text('2 chapters'), findsOneWidget);
      final titles = find.text(_linked.book.title).evaluate().length;
      await press(tester, find.text('Apply'));
      expect(web.applied, hasLength(1));
      expect(web.closed, 1);
      expect(find.byTooltip('Fetch Actions'), findsNothing);
      expect(find.text('Synthetic browser'), findsNothing);
      expect(titles, 1);
    },
  );

  testWidgets(
    'a saved preview keeps its Arabic label and hides unsupported actions',
    (tester) async {
      final web = _StaticPage()..value = _status(actions: const {});
      await _launch(tester, web, narrow: true);
      expect(find.text('معاينة محفوظة لصفحة الكتاب العامة'), findsOneWidget);
      expect(find.text(_origin), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byIcon(Icons.refresh_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a saved public preview has no live navigation controls', (
    tester,
  ) async {
    final web = _StaticPage();
    await _launch(tester, web);
    expect(find.text('Saved preview of the public book page'), findsOneWidget);
    expect(find.text(_origin), findsOneWidget);
    for (final label in ['Back', 'Forward', 'Reload page', 'Stop']) {
      expect(find.byTooltip(label), findsNothing);
    }
    await _menu(tester);
    expect(find.text('Fetch Book Details'), findsOneWidget);
    await press(tester, find.text('Cancel'));
    await press(tester, find.byTooltip('Close'));
    expect(web.commands, isEmpty);
    expect(web.closed, 1);
  });

  testWidgets(
    'a changed approved origin ends the session even with a ready page',
    (tester) async {
      final web = _Web();
      await _launch(tester, web);
      await _menu(tester);
      web.value = _status(
        origin: 'https://other.invalid',
        approved: 'https://other.invalid',
      );
      await tester.pumpAndSettle();
      expect(web.closed, 1);
      expect(find.text('Fetch Book Details'), findsNothing);
      expect(web.prepared, isEmpty);
      expect(web.applied, isEmpty);
    },
  );

  testWidgets(
    'navigation while applying retires stale approval without reviving controls',
    (tester) async {
      final web = _Web();
      final state = await _launch(tester, web);
      await _menu(tester);
      await press(tester, find.text('Fetch Book Details'));
      web.saving = Completer<void>();
      await tester.tap(find.text('Apply'));
      await tester.pump();
      web.value = _status(page: 'page-b');
      web.saving!.completeError(const SourceFailure(SourceIssue.changed));
      await tester.pumpAndSettle();
      expect(web.closed, 1);
      expect(find.byTooltip('Fetch Actions'), findsNothing);
      expect(find.text('Book updated.'), findsNothing);
      expect(state.books.requested, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Back during preparation retires only that request on the same page',
    (tester) async {
      final web = _Web();
      await _launch(tester, web);
      await _menu(tester);
      final pending = web.pending = Completer<BookPageReview>();
      await tester.tap(find.text('Fetch Book Details'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      web.pending = null;
      await _menu(tester);
      pending.complete(_preview);
      await tester.pumpAndSettle();
      expect(web.discarded, [_preview.receipt]);
      expect(find.text('Fetch All Chapters'), findsOneWidget);
      expect(find.text(_preview.title), findsNothing);
      expect(web.applied, isEmpty);
    },
  );

  testWidgets('a covered route cannot use the old review again', (
    tester,
  ) async {
    final web = _Web();
    final state = await _launch(tester, web);
    await _menu(tester);
    await press(tester, find.text('Fetch All Chapters'));
    final nav = Navigator.of(tester.element(find.text(_preview.title)));
    unawaited(
      nav.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    nav.pop();
    await tester.pumpAndSettle();
    expect(web.closed, 1);
    expect(find.text(_preview.title), findsNothing);
    expect(web.applied, isEmpty);
    expect(state.books.requested, isEmpty);
  });

  testWidgets('a linked book explains a missing embedded browser', (
    tester,
  ) async {
    final library = ChapterLibrary();
    final book = await library.linkSource('fixture', _linked);
    await openBook(tester, library, book);
    final labels = tester.element(find.byType(BookPage)).l10n;
    final globe = await _websiteAction(tester);
    expect(globe, findsOneWidget);
    await press(tester, globe);
    expect(find.text(labels.bookWebUnsupported), findsOneWidget);
    expect(find.text(labels.bookWebActions), findsNothing);
  });

  testWidgets('a projected illustrated identity is not a public website', (
    tester,
  ) async {
    final library = ChapterLibrary();
    final book = await library.linkSource('fixture', (
      book: (
        title: _linked.book.title,
        author: _linked.book.author,
        url: _linked.book.url.resolve('/.omnira/illustrated/v1/work'),
      ),
      genres: null,
      publicationStatus: null,
      summary: _linked.summary,
      chapters: _linked.chapters,
    ));
    await openBook(tester, library, book);
    final labels = tester.element(find.byType(BookPage)).l10n;
    expect(find.byTooltip(labels.bookWebsite), findsNothing);
    expect(await _websiteAction(tester), findsNothing);
    expect(find.text(labels.bookWebLoadPreview), findsNothing);
  });

  testWidgets('a local book has no website action', (tester) async {
    final library = ChapterLibrary();
    final book = await library.saveBook('Local', 'Writer', [
      (title: 'Part one', text: 'Text'),
    ]);
    await openBook(tester, library, book);
    final labels = tester.element(find.byType(BookPage)).l10n;
    expect(find.byTooltip(labels.bookWebsite), findsNothing);
    expect(await _websiteAction(tester), findsNothing);
    expect(find.text(labels.bookWebsite), findsNothing);
  });

  testWidgets('loading and a wrong page cannot fetch, navigation is explicit', (
    tester,
  ) async {
    final web = _Web()..value = _status(loading: true);
    await _launch(tester, web);
    expect(find.text(_origin), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      .45,
    );
    expect(web.commands, isEmpty);
    await _menu(tester);
    expect(find.text('Fetch Book Details'), findsNothing);
    await press(tester, find.byTooltip('Stop'));
    web.value = _status(origin: 'https://other.invalid');
    await tester.pumpAndSettle();
    await _menu(tester);
    expect(find.text('Fetch Book Details'), findsNothing);
    web.value = _status(page: null);
    await tester.pumpAndSettle();
    await _menu(tester);
    expect(web.prepared, isEmpty);
    for (final label in ['Back', 'Forward', 'Reload page']) {
      await press(tester, find.byTooltip(label));
    }
    expect(web.commands, [
      BookWebCommand.stop,
      BookWebCommand.back,
      BookWebCommand.forward,
      BookWebCommand.reload,
    ]);
    expect(web.builds, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(web.closed, 1);
  });

  testWidgets(
    'cancel and Back never apply, approved changes refresh only the open book',
    (tester) async {
      final web = _Web();
      final state = await _launch(tester, web);
      await _menu(tester);
      await press(tester, find.text('Cancel'));
      expect(web.prepared, isEmpty);
      await _menu(tester);
      await press(tester, find.text('Fetch Book Details'));
      expect(find.text(_preview.title), findsOneWidget);
      expect(find.text(_preview.author), findsOneWidget);
      expect(find.textContaining('private-test-receipt'), findsNothing);
      expect(web.applied, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(web.discarded, [_preview.receipt]);
      expect(find.text('Synthetic browser'), findsOneWidget);
      expect(state.books.requested, isEmpty);

      await _menu(tester);
      await press(tester, find.text('Fetch All Chapters'));
      expect(find.text('34 chapters'), findsOneWidget);
      expect(web.prepared, [
        (BookPageAction.details, 'page-a'),
        (BookPageAction.chapters, 'page-a'),
      ]);
      web.saving = Completer<void>();
      await tester.tap(find.text('Apply'));
      await tester.tap(find.text('Apply'));
      await tester.pump();
      expect(web.applied, [
        (BookPageAction.chapters, 'page-a', _preview.receipt),
      ]);
      expect(state.books.requested, isEmpty);
      web.saving!.complete();
      await tester.pumpAndSettle();
      expect(web.closed, 1);
      expect(find.byType(BookPage), findsOneWidget);
      expect(state.books.requested, [
        [web.opened.single.bookId],
      ]);
    },
  );

  testWidgets('same origin navigation invalidates a preview and a late read', (
    tester,
  ) async {
    final web = _Web();
    await _launch(tester, web);
    await _menu(tester);
    await press(tester, find.text('Fetch Book Details'));
    web.value = _status(page: 'page-b');
    await tester.pumpAndSettle();
    expect(find.text(_preview.title), findsNothing);
    expect(web.discarded, [_preview.receipt]);

    web.pending = Completer<BookPageReview>();
    await _menu(tester);
    await tester.tap(find.text('Fetch All Chapters'));
    await tester.pump();
    web.value = _status(page: 'page-c');
    web.pending!.complete(_preview);
    await tester.pumpAndSettle();
    expect(web.discarded, [_preview.receipt, _preview.receipt]);
    expect(web.applied, isEmpty);
    expect(find.text(_preview.title), findsNothing);
  });

  testWidgets(
    'owner replacement closes a pending session without opening another',
    (tester) async {
      final web = _Web()..opening = Completer<BookWebView>();
      final state = await _launch(tester, web);
      final next = _Web();
      final replacement = AppServices.create(openBookWebView: next.open);
      addTearDown(replacement.dispose);
      state.owner.value = replacement;
      await tester.pump();
      web.opening!.complete(web);
      await tester.pumpAndSettle();
      expect(next.opened, isEmpty);
      expect(web.closed, 1);
      expect(find.text('Synthetic browser'), findsNothing);
    },
  );

  testWidgets('a rapid privacy cycle drops the review before approval', (
    tester,
  ) async {
    final web = _Web();
    final state = await _launch(tester, web);
    await _menu(tester);
    await press(tester, find.text('Fetch Book Details'));
    state.lock.background();
    state.lock.resume();
    await tester.pumpAndSettle();
    expect(web.closed, 1);
    expect(find.text(_preview.title), findsNothing);
    expect(find.text('Synthetic browser'), findsNothing);
    expect(web.applied, isEmpty);
    expect(state.books.requested, isEmpty);
  });

  testWidgets(
    'a parser failure and stale approval reveal no raw exception or success',
    (tester) async {
      final web = _Web()..failure = StateError('private-test-provider');
      final state = await _launch(tester, web);
      await _menu(tester);
      await press(tester, find.text('Fetch All Chapters'));
      expect(find.textContaining('private-test-provider'), findsNothing);
      expect(web.applied, isEmpty);
      web.failure = null;
      await _menu(tester);
      await press(tester, find.text('Fetch Book Details'));
      web.saving = Completer<void>();
      await tester.tap(find.text('Apply'));
      await tester.pump();
      web.saving!.completeError(const SourceFailure(SourceIssue.changed));
      await tester.pumpAndSettle();
      expect(web.discarded, [_preview.receipt]);
      expect(find.text(_preview.title), findsNothing);
      expect(state.books.requested, isEmpty);
      expect(find.text('Synthetic browser'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow Arabic E-Ink shows only supported actions and Escape cancels',
    (tester) async {
      final web = _Web();
      await _launch(tester, web, narrow: true);
      final fab = find.byType(FloatingActionButton);
      expect(Directionality.of(tester.element(fab)), TextDirection.rtl);
      final cancel = tester.element(fab).l10n.cancel;
      await press(tester, fab);
      expect(find.text(cancel).hitTestable(), findsOneWidget);
      expect(find.text('جلب كل الفصول'), findsOneWidget);
      await press(tester, find.text(cancel));
      web.value = _status(actions: const {BookPageAction.details});
      await tester.pumpAndSettle();
      await press(tester, fab);
      expect(find.text('جلب تفاصيل الكتاب'), findsOneWidget);
      expect(find.text('جلب كل الفصول'), findsNothing);
      await press(tester, find.text('جلب تفاصيل الكتاب'));
      expect(find.text(_preview.title), findsOneWidget);
      expect(find.text('مكتمل'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(web.discarded, [_preview.receipt]);
      expect(web.applied, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
