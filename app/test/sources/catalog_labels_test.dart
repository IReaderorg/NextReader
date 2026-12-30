import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/reader/presentation/reader_navigation.dart';
import 'package:omnira/features/sources/domain/browse_feed.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/use_cases.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/browse_page.dart';
import 'package:omnira/features/sources/presentation/details_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import 'fixtures.dart';

class _Ordered extends TestCatalog implements OrderedCatalog {
  final orders = <SourceOrder>[];

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    if (page != 1) return [];
    orders.add(order);
    return [book];
  }
}

class _Filtered extends _Ordered implements FilteredCatalog {
  final pages = <(String, int)>[];
  final requests = <(String, int, SourceOrder?, Map<String, String>)>[];
  final searches = <String>[];
  int discoveries = 0;
  bool changed = false;
  bool noResults = false;
  SourceIssue? browseFailure;
  SourceIssue? secondPageFailure;
  Object? failure;
  Completer<CatalogPage>? delay;
  bool Function()? obsolete;

  @override
  Future<List<SourceFilterChoice>> filterChoices(Source source) async {
    discoveries++;
    if (failure case final problem?) throw problem;
    return [
      (
        id: 'genre',
        label: 'Género',
        options: ['Fantasía', if (!changed) 'تاریخی'],
      ),
    ];
  }

  @override
  Future<CatalogPage> browsePage(
    Source source,
    String query,
    int page, {
    required SourceOrder? order,
    required Map<String, String> choices,
    required bool Function() cancelled,
  }) async {
    if (choices.isEmpty) {
      pages.add((source.id, page));
      searches.add(query);
      if (browseFailure case final issue?) throw SourceFailure(issue);
      if (noResults) return (books: <RemoteBook>[], hasNext: false);
      if (query.isEmpty) {
        return (
          books: await browseOrdered(source, order!, page),
          hasNext: false,
        );
      }
      return (
        books: [
          (
            title: query,
            author: 'Author',
            url: source.base.resolve('/result/$page'),
          ),
        ],
        hasNext: source.id == 'long' && page == 1,
      );
    }
    requests.add((query, page, order, choices));
    if (page == 2 && secondPageFailure != null) {
      throw SourceFailure(secondPageFailure!);
    }
    obsolete = cancelled;
    if (delay case final blocked?) return blocked.future;
    return (
      books: [
        (
          title: 'Filtered $page',
          author: 'Author',
          url: source.base.resolve('/choice/$page'),
        ),
      ],
      hasNext: query.isNotEmpty && page == 1,
    );
  }
}

class _Site extends Store implements SourceSiteAccess {
  int visits = 0;

  @override
  Future<SiteVisit> visitSite(
    Source source, {
    required bool recoverSession,
    required SiteLabels labels,
    required bool Function() current,
    required Stream<void> changes,
  }) async {
    expect(source, same(testSource));
    expect(recoverSession && current(), isTrue);
    visits++;
    return SiteVisit.completed;
  }
}

Future<SourceRegistry> _browse(
  WidgetTester tester,
  _Filtered catalog, {
  String language = 'es',
  Store? store,
}) async {
  final registry = SourceRegistry(store ?? Store());
  await registry.install([testSource], null);
  final linked = SourceLibrary(
    PreviewLibrary(empty: true),
    registry,
    catalog,
    QueueProbe(),
  );
  addTearDown(linked.dispose);
  await tester.pumpWidget(
    DownloadScope(
      downloads: linked,
      child: localizedFeature(
        BrowsePage(
          sources: [testSource],
          onSave: (_, _, _, {existing}) async => fail('Unexpected save'),
        ),
        language: language,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return registry;
}

void main() {
  testWidgets('reinstalling the same source retires a failed catalog', (
    tester,
  ) async {
    final catalog = _Filtered()..browseFailure = SourceIssue.timeout;
    final registry = await _browse(tester, catalog);
    final s = tester.element(find.byType(BrowsePage)).l10n;
    expect(find.text(s.tryAgain), findsOneWidget);
    final prior = registry.find(testSource.id);
    await registry.install([testSource], null);
    await tester.pumpAndSettle();
    expect(registry.find(testSource.id), isNot(same(prior)));
    expect(find.text(s.catalogChanged), findsOneWidget);
    expect(find.text(s.tryAgain), findsNothing);
    expect(catalog.pages, [(testSource.id, 1)]);
  });

  for (final issue in [SourceIssue.timeout, SourceIssue.verificationRequired]) {
    testWidgets(
      '$issue resumes the failed filtered page and keeps prior books',
      (tester) async {
        final catalog = _Filtered()..secondPageFailure = issue;
        final site = _Site();
        await _browse(tester, catalog, store: site);
        final s = tester.element(find.byType(BrowsePage)).l10n;
        await tapVisible(tester, find.text(s.filter));
        await tapVisible(tester, find.text(s.catalogFilterDefault).first);
        await tapVisible(tester, find.text('تاریخی').last);
        await tapVisible(tester, find.widgetWithText(ListTile, s.latest));
        await tapVisible(tester, find.text(s.apply));
        await tapVisible(tester, find.byTooltip(s.search));
        await tester.enterText(find.byType(TextField), 'Ocean');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(catalog.requests.map((r) => r.$2), [1, 1, 2]);
        expect(find.text('Filtered 1'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Private draft');
        final blocked = catalog.delay = Completer<CatalogPage>();
        catalog.secondPageFailure = null;
        if (issue == SourceIssue.verificationRequired) {
          await tester.tap(find.text(s.sourceOpenSite));
        } else {
          await tester.tap(find.text(s.tryAgain));
          await tester.tap(find.text(s.tryAgain));
        }
        await tester.pump();
        expect(site.visits, issue == SourceIssue.verificationRequired ? 1 : 0);
        expect(find.text('Filtered 1'), findsOneWidget);
        expect(catalog.requests.map((r) => r.$2), [1, 1, 2, 2]);
        expect(catalog.requests.last.$1, 'Ocean');
        expect(catalog.requests.last.$3, SourceOrder.latest);
        expect(catalog.requests.last.$4, {'genre': 'تاریخی'});
        blocked.complete((books: [catalog.book], hasNext: false));
        await tester.pumpAndSettle();
        expect(find.text('Filtered 1'), findsOneWidget);
        expect(find.text('Waves'), findsOneWidget);
        expect(catalog.requests, hasLength(4));
      },
    );
  }

  for (final width in [320.0, 1100.0]) {
    testWidgets(
      'Refresh is available on empty, error, verification and loaded pages at $width',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 780));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final catalog = _Filtered()..noResults = true;
        final registry = await _browse(tester, catalog);
        final s = tester.element(find.byType(BrowsePage)).l10n;
        final refresh = find.byTooltip(s.refresh);
        expect(find.text(s.noResultsFound), findsOneWidget);
        for (final issue in [
          SourceIssue.timeout,
          SourceIssue.verificationRequired,
        ]) {
          catalog.browseFailure = issue;
          await tester.tap(refresh);
          await tester.pumpAndSettle();
          expect(refresh.hitTestable(), findsOneWidget);
        }
        catalog
          ..browseFailure = null
          ..noResults = false;
        await tester.tap(refresh);
        await tester.pumpAndSettle();
        expect(find.text('Waves'), findsOneWidget);
        await tester.tap(refresh);
        await tester.pumpAndSettle();
        expect(catalog.pages, List.filled(5, (testSource.id, 1)));
        await registry.enable(testSource.id, false);
        await tester.pumpAndSettle();
        expect(refresh, findsNothing);
      },
    );
  }

  for (final width in [320.0, 392.0]) {
    testWidgets(
      'Browse toolbar stays single-row on phone width $width with overflow settings and layout',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 780));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final catalog = _Filtered();
        await _browse(tester, catalog);
        final s = tester.element(find.byType(BrowsePage)).l10n;
        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(appBar.bottom, isNull);
        expect(find.byTooltip(s.refresh), findsOneWidget);
        expect(find.byTooltip(s.search), findsOneWidget);
        if (width >= 360) {
          expect(find.byIcon(Icons.public_rounded), findsOneWidget);
        }
        final overflow = find.byIcon(Icons.more_vert_rounded);
        expect(overflow, findsOneWidget);
        await tester.tap(overflow);
        await tester.pumpAndSettle();
        expect(find.text(s.sourceReportSettings), findsOneWidget);
        expect(find.text(s.layout), findsOneWidget);
      },
    );
  }

  testWidgets('Refresh sends only the submitted search, never the draft', (
    tester,
  ) async {
    final catalog = _Filtered();
    await _browse(tester, catalog, language: 'ar');
    final s = tester.element(find.byType(BrowsePage)).l10n;
    await tapVisible(tester, find.byTooltip(s.search));
    await tester.enterText(find.byType(TextField), 'Ocean');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Unsubmitted draft');
    await tapVisible(tester, find.byTooltip(s.refresh));
    expect(catalog.searches, ['', 'Ocean', 'Ocean']);
    expect(find.text('Unsubmitted draft'), findsOneWidget);
    expect(find.text('Ocean'), findsOneWidget);
  });

  testWidgets('Refresh keeps the selected tab and filters and coalesces taps', (
    tester,
  ) async {
    final catalog = _Filtered();
    await _browse(tester, catalog);
    final s = tester.element(find.byType(BrowsePage)).l10n;
    await tapVisible(tester, find.text(s.filter));
    await tapVisible(tester, find.text(s.catalogFilterDefault).first);
    await tapVisible(tester, find.text('تاریخی').last);
    await tapVisible(tester, find.widgetWithText(ListTile, s.latest));
    await tapVisible(tester, find.text(s.apply));
    final blocked = catalog.delay = Completer<CatalogPage>();
    final refresh = find.byTooltip(s.refresh);
    await tester.tap(refresh);
    await tester.tap(refresh);
    await tester.pump();
    expect(catalog.requests, hasLength(2));
    expect(catalog.requests.last.$3, SourceOrder.latest);
    expect(catalog.requests.last.$4, {'genre': 'تاریخی'});
    blocked.complete((books: [catalog.book], hasNext: false));
    await tester.pumpAndSettle();
    expect(find.text('Waves'), findsOneWidget);
    expect(catalog.requests, hasLength(2));
  });

  test('a nonempty final listing does not request another page', () async {
    final catalog = _Filtered();
    final feed = BrowseFeed([testSource], FindBooks(catalog));
    await feed.restart();
    expect(feed.matches, hasLength(1));
    expect(feed.more, isFalse);
    await feed.load();
    expect(catalog.pages, [(testSource.id, 1)]);
  });

  test('global search continues only guests with a next page', () async {
    final catalog = _Filtered();
    final longer = Source(
      id: 'long',
      name: 'Two pages',
      base: Uri.parse('https://long.example.org/'),
      language: 'en',
      version: 1,
    );
    final feed = BrowseFeed([testSource, longer], FindBooks(catalog));
    await feed.restart(query: 'Sea');
    expect(feed.more, isTrue);
    await feed.load();
    expect(feed.matches, hasLength(3));
    expect(feed.more, isFalse);
    expect(catalog.pages, [(testSource.id, 1), ('long', 1), ('long', 2)]);
    await feed.restart(query: 'Pier');
    expect(catalog.pages.skip(3), [(testSource.id, 1), ('long', 1)]);
  });

  test(
    'filter input stays local to one source across pages and stale results',
    () async {
      final catalog = _Filtered();
      final feed = BrowseFeed([testSource], FindBooks(catalog));
      final choices = {'genre': 'تاریخی'};
      await feed.restart(query: 'Waves', filters: choices);
      choices.clear();
      await feed.load();
      await feed.load();
      expect(feed.more, isFalse);
      expect(catalog.requests.map((row) => row.$2), [1, 2]);
      expect(catalog.requests.last.$1, 'Waves');
      expect(catalog.requests.last.$4, {'genre': 'تاریخی'});

      final blocked = Completer<CatalogPage>();
      catalog.delay = blocked;
      final old = feed.restart(query: 'obsolete');
      final stale = catalog.obsolete!;
      expect(stale(), isFalse);
      await feed.restart(filters: const {});
      expect(stale(), isTrue);
      blocked.complete((books: const <RemoteBook>[], hasNext: true));
      await old;
      expect(feed.matches.single.book.title, catalog.book.title);
      expect(feed.filters, isEmpty);
      feed.close();
    },
  );

  testWidgets(
    'a Spanish sheet stages the guest choice and resets to defaults',
    (tester) async {
      final catalog = _Filtered();
      await _browse(tester, catalog);
      expect(catalog.discoveries, 0);
      final s = tester.element(find.byType(BrowsePage)).l10n;
      await tapVisible(tester, find.text(s.filter));
      expect(find.text('Género'), findsOneWidget);
      expect(find.text(s.catalogFilterHint), findsOneWidget);
      await tapVisible(tester, find.text(s.catalogFilterDefault).first);
      await tapVisible(tester, find.text('تاریخی').last);
      expect(catalog.requests, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(catalog.requests, isEmpty);

      await tapVisible(tester, find.text(s.filter));
      await tapVisible(tester, find.text(s.catalogFilterDefault).first);
      await tapVisible(tester, find.text('تاریخی').last);
      await tapVisible(tester, find.widgetWithText(ListTile, s.latest));
      expect(catalog.requests, isEmpty);
      await tapVisible(tester, find.text(s.apply));
      expect(catalog.requests.single.$3, SourceOrder.latest);
      expect(catalog.requests.single.$4, {'genre': 'تاریخی'});
      expect(find.text('Filtered 1'), findsOneWidget);
      catalog.changed = true;
      await tapVisible(tester, find.text(s.filter));
      expect(find.text(s.catalogChanged), findsOneWidget);
      await tapVisible(tester, find.text(s.reset));
      expect(catalog.requests, hasLength(1));
      expect(catalog.orders.last, SourceOrder.latest);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an RTL sheet hides provider failures and revoked choices', (
    tester,
  ) async {
    final catalog = _Filtered()..failure = StateError('private fixture');
    final registry = await _browse(tester, catalog, language: 'ar');
    final s = tester.element(find.byType(BrowsePage)).l10n;
    await tapVisible(tester, find.text(s.filter));
    expect(find.textContaining('private fixture'), findsNothing);
    catalog.failure = null;
    await tapVisible(tester, find.text(s.tryAgain));
    expect(find.text('Género'), findsOneWidget);
    await registry.enable(testSource.id, false);
    await tester.pumpAndSettle();
    expect(find.text('Género'), findsNothing);
    expect(catalog.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Spanish browse filters keep order changes and source deactivation visible',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = _Ordered();
      final linked = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(linked.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: linked,
          child: localizedFeature(
            BrowsePage(
              sources: [testSource],
              onSave: (_, _, _, {existing}) async => fail('Unexpected save'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(BrowsePage)).l10n;
      expect(find.byTooltip(s.sourceReportSettings), findsOneWidget);
      expect(catalog.orders, [SourceOrder.popular]);
      await tapVisible(tester, find.text(s.filter));
      expect(find.text('Filtro de exploración'), findsOneWidget);
      await tapVisible(tester, find.widgetWithText(ListTile, s.latest));
      expect(catalog.orders, [SourceOrder.popular, SourceOrder.latest]);
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(find.textContaining('La fuente ha cambiado'), findsOneWidget);
      expect(find.text(s.filter), findsNothing);
      expect(catalog.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Spanish source chapter selection and live paging preserve titles and selection boundaries',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = TestCatalog()..release.complete();
      final linked = SourceLibrary(
        PreviewLibrary(empty: true),
        registry,
        catalog,
        QueueProbe(),
      );
      addTearDown(linked.dispose);
      final selections = <List<String>>[];
      await tester.pumpWidget(
        DownloadScope(
          downloads: linked,
          child: localizedFeature(
            DetailsPage(
              match: (source: testSource, book: catalog.book),
              onSave: (source, details, chapters, {existing}) async {
                selections.add([for (final chapter in chapters) chapter.title]);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(DetailsPage)).l10n;
      expect(find.text(s.addToLibrary), findsOneWidget);
      expect(find.text('Waves'), findsOneWidget);
      await tapVisible(tester, find.text(s.selectChapters));
      expect(find.text('Descargar 0'), findsOneWidget);
      await tapVisible(tester, find.text('Cancelar selección'));
      expect(selections, isEmpty);
      await tapVisible(tester, find.text(s.selectChapters));
      await tapVisible(tester, find.text('Summer'));
      await tapVisible(tester, find.text('Descargar 1'));
      expect(selections, isEmpty);
      final dialog = find.byType(AlertDialog);
      final confirm = find.descendant(
        of: dialog,
        matching: find.widgetWithText(FilledButton, s.addToLibrary),
      );
      expect(confirm, findsOneWidget);
      await tapVisible(
        tester,
        find.descendant(of: dialog, matching: find.text(s.cancel)),
      );
      expect(dialog, findsNothing);
      expect(selections, isEmpty);
      await tapVisible(tester, find.text('Descargar 1'));
      await tapVisible(tester, confirm);
      expect(selections, [
        ['Summer'],
      ]);
      expect(catalog.calls, isEmpty);
      expect(find.textContaining('Gestiona las descargas'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Spring'));
      Finder chapter(String label) => find.descendant(
        of: find.byType(ReaderNavigationBar),
        matching: find.bySemanticsLabel(RegExp(label)),
      );
      expect(chapter('Capítulo 1 de 2'), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.nextChapter));
      expect(catalog.calls, ['Spring', 'Summer']);
      expect(chapter('Capítulo 1 de 2'), findsNothing);
      expect(chapter('Capítulo 2 de 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
