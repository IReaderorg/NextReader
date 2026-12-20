import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/sources/domain/browse_feed.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/use_cases.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/presentation/browse_page.dart';
import 'package:nextreader/features/sources/presentation/details_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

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
  int discoveries = 0;
  bool changed = false;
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

Future<SourceRegistry> _browse(
  WidgetTester tester,
  _Filtered catalog, {
  String language = 'es',
}) async {
  final registry = SourceRegistry(Store());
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
      expect(selections, [
        ['Summer'],
      ]);
      expect(catalog.calls, isEmpty);
      expect(find.textContaining('Gestiona las descargas'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Spring'));
      expect(find.bySemanticsLabel(RegExp('Capítulo 1 de 2')), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.nextChapter));
      expect(catalog.calls, ['Spring', 'Summer']);
      expect(find.bySemanticsLabel(RegExp('Capítulo 2 de 2')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
