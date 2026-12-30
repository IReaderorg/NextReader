import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/library/presentation/book_tile.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/presentation/browse_page.dart';
import 'package:omnira/features/sources/presentation/shared.dart'
    show SourceBody;
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../l10n/feature_locale.dart';
import '../shelf/shelf_workflow_test.dart' show protectedShelf;
import '../support/category_rules_fixture.dart';
import 'fixtures.dart';

Source _source(
  String id, {
  bool searchable = true,
  bool adult = false,
  List<String> types = const [],
}) => Source(
  id: id,
  name: id,
  base: testSource.base,
  language: 'es',
  version: 1,
  canSearch: searchable,
  adult: adult,
  supportedTypes: types,
);

final class _ObservedProvider extends Source {
  _ObservedProvider()
    : super(
        id: 'zz.fixture',
        name: 'ZZ Fixture',
        base: testSource.base,
        language: 'en',
        version: 1,
      );

  int inspections = 0;
  @override
  bool get adult {
    inspections++;
    return super.adult;
  }
}

class _Catalog extends TestCatalog implements FilteredCatalog {
  final requests = <(String, String, int)>[];
  final cancellations = <bool Function()>[];
  final blocked = <String>{};
  final ready = Completer<void>();
  final failures = <String>{};

  @override
  Future<List<SourceFilterChoice>> filterChoices(Source source) async => [];

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) => fail('Global search must never browse a default listing');

  @override
  Future<CatalogPage> browsePage(
    Source source,
    String query,
    int page, {
    required SourceOrder? order,
    required Map<String, String> choices,
    required bool Function() cancelled,
  }) async {
    requests.add((source.id, query, page));
    cancellations.add(cancelled);
    if (blocked.contains(source.id)) await ready.future;
    if (failures.remove(source.id)) {
      throw const SourceFailure(SourceIssue.timeout);
    }
    return (
      books: [
        (
          title: '${source.id} result $page',
          author: 'Author',
          url: source.base.resolve('/result/$page'),
        ),
      ],
      hasNext: source == testSource && page == 1,
    );
  }
}

Future<AppStrings> _open(
  WidgetTester tester,
  SourceRegistry registry,
  _Catalog catalog, {
  bool incognito = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(480, 1080));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final library = PreviewLibrary();
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  if (incognito) await settings.update(incognito: true);
  final security = await protectedShelf();
  final services = AppServices.create(
    categoryRules: CategoryRulesFixture(library),
  );
  addTearDown(services.dispose);
  final downloads = SourceLibrary(library, registry, catalog, QueueProbe());
  addTearDown(downloads.dispose);
  await tester.pumpWidget(
    AppServicesScope(
      services: services,
      child: SecurityScope(
        controller: security,
        child: DownloadScope(
          downloads: downloads,
          child: ReadingScope(
            preferences: settings,
            child: localizedFeature(
              BrowsePage.global(
                onSave: (_, _, _, {existing}) async => fail('Unexpected save'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final s = tester.element(find.byType(BrowsePage)).l10n;
  await tester.enterText(find.byType(TextField), 'Rain');
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pumpAndSettle();
  expect(_tile('An Atlas of Rain'), findsOneWidget);
  expect(catalog.requests, isEmpty);
  await tester.enterText(find.byType(TextField), 'Atlas');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
  expect(_tile('An Atlas of Rain'), findsOneWidget);
  expect(catalog.requests, isEmpty);
  return s;
}

Finder _tile(String title) =>
    find.byWidgetPredicate((w) => w is BookTile && w.title == title);

// The status indicator can animate while another source is pending.
Future<void> _press(WidgetTester tester, Finder control) async {
  await tester.ensureVisible(control);
  await tester.pump();
  await tester.tap(control);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

void main() {
  testWidgets(
    'offline search opens the local book without any enabled sources',
    (tester) async {
      final registry = SourceRegistry(Store());
      final catalog = _Catalog();
      final s = await _open(tester, registry, catalog);
      await tapVisible(tester, find.text(s.favorite));
      expect(_tile('An Atlas of Rain'), findsNothing);
      await tapVisible(tester, find.text(s.all));
      await tapVisible(tester, _tile('An Atlas of Rain'));
      expect(
        tester.widget<BookPage>(find.byType(BookPage)).book.title,
        'An Atlas of Rain',
      );
      expect(catalog.requests, isEmpty);
    },
  );

  testWidgets('keyboard review cancels on Escape and sends only on approval', (
    tester,
  ) async {
    final registry = SourceRegistry(Store());
    await registry.install([testSource, _source('declined')], null);
    final catalog = _Catalog();
    final s = await _open(tester, registry, catalog);
    final consent = find.text(s.globalSearchConsent);

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    Future<void> tabTo(String label) async {
      final target = find.text(label);
      for (var i = 0; i < 12; i++) {
        if (Focus.of(tester.element(target)).hasPrimaryFocus) return;
        await press(LogicalKeyboardKey.tab);
      }
      fail('Tab did not reach the search control');
    }

    Future<void> review() async {
      await tabTo(s.globalSearchOnline);
      await press(LogicalKeyboardKey.enter);
      expect(consent, findsOneWidget);
      expect(catalog.requests, isEmpty);
    }

    await review();
    await tabTo(s.cancel);
    await tabTo(s.readerSourceCount(s.globalSearchOnline, 2));
    await press(LogicalKeyboardKey.escape);
    expect(consent, findsNothing);
    expect(_tile('An Atlas of Rain'), findsOneWidget);
    expect(catalog.requests, isEmpty);

    await review();
    await tabTo('declined');
    await press(LogicalKeyboardKey.space);
    await tabTo(s.readerSourceCount(s.globalSearchOnline, 1));
    expect(catalog.requests, isEmpty);
    await press(LogicalKeyboardKey.enter);
    expect(consent, findsNothing);
    expect(catalog.requests, [(testSource.id, 'Atlas', 1)]);
    expect(_tile('shelf result 1'), findsOneWidget);
  });

  testWidgets(
    'a result refresh targets only its reviewed source and expires on edit',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource, _source('second')], null);
      final catalog = _Catalog();
      final s = await _open(tester, registry, catalog);
      await _press(tester, find.text(s.globalSearchOnline));
      expect(catalog.requests, isEmpty);
      await _press(
        tester,
        find.text(s.readerSourceCount(s.globalSearchOnline, 2)),
      );
      await tester.pumpAndSettle();
      expect(catalog.requests, hasLength(2));
      final buttons = find.byTooltip(s.refresh);
      expect(buttons, findsNWidgets(2));
      final repeat = tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.refresh_rounded).last,
          )
          .onPressed!;
      catalog.blocked.add('second');
      await _press(tester, buttons.last);
      repeat();
      expect(catalog.requests, hasLength(3));
      expect(catalog.requests.last, ('second', 'Atlas', 1));
      expect(_tile('shelf result 1'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Local only');
      await tester.pump(const Duration(milliseconds: 220));
      repeat();
      expect(catalog.cancellations.last(), isTrue);
      catalog.ready.complete();
      await tester.pumpAndSettle();
      expect(catalog.requests, hasLength(3));
    },
  );

  testWidgets(
    'review sends only the selected query and retry targets one failed provider',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.setShowAdult(true);
      await registry.install([
        testSource,
        _source('second'),
        _source('declined', types: const ['movie', 'series']),
        _source('disabled'),
        _source('listing', searchable: false),
        _source('restricted', adult: true),
      ], null);
      registry.restrictAdult(true);
      await registry.enable('disabled', false);
      final catalog = _Catalog()..failures.add('second');
      final s = await _open(tester, registry, catalog);
      await _press(tester, find.text(s.globalSearchOnline));
      expect(find.text(s.globalSearchConsent), findsOneWidget);
      expect(find.textContaining(s.providerMovie), findsOneWidget);
      expect(find.text('disabled'), findsNothing);
      expect(find.text('listing'), findsNothing);
      expect(find.text('restricted'), findsNothing);
      expect(catalog.requests, isEmpty);
      await _press(tester, find.text('declined'));
      await _press(
        tester,
        find.text(s.readerSourceCount(s.globalSearchOnline, 2)),
      );
      await tester.pumpAndSettle();
      expect(catalog.requests, [
        (testSource.id, 'Atlas', 1),
        ('second', 'Atlas', 1),
      ]);
      final hit = tester.widget<BookTile>(_tile('shelf result 1'));
      expect(hit.author, contains(testSource.name));
      await tapVisible(tester, find.text(s.tryAgain));
      expect(_tile('second result 1'), findsOneWidget);
      expect(catalog.requests.last, ('second', 'Atlas', 1));
      await tapVisible(tester, find.text(s.nextPage));
      expect(_tile('shelf result 2'), findsOneWidget);
      expect(catalog.requests.last, (testSource.id, 'Atlas', 2));
      expect(catalog.requests, hasLength(4));
      await tester.enterText(find.byType(TextField), 'Orchard');
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      expect(_tile('Wild Orchard'), findsOneWidget);
      expect(_tile('shelf result 1'), findsNothing);
      expect(catalog.requests, hasLength(4));
    },
  );

  testWidgets('an open review cannot send after an installation is replaced', (
    tester,
  ) async {
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final catalog = _Catalog();
    final s = await _open(tester, registry, catalog);
    await _press(tester, find.text(s.globalSearchOnline));
    final send = find.widgetWithText(
      FilledButton,
      s.readerSourceCount(s.globalSearchOnline, 1),
    );
    final oldSubmit = tester.widget<FilledButton>(send).onPressed!;
    await registry.install([_source(testSource.id)], null);
    oldSubmit();
    await tester.pump();
    await tester.pump();
    expect(send, findsNothing);
    expect(find.text(s.globalSearchChanged), findsOneWidget);
    await _press(tester, find.text(s.close));
    expect(catalog.requests, isEmpty);
    expect(_tile('An Atlas of Rain'), findsOneWidget);
  });

  testWidgets(
    'editing a pending search cancels it and keeps the next query local',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = _Catalog()..blocked.add(testSource.id);
      final s = await _open(tester, registry, catalog);
      await _press(tester, find.text(s.globalSearchOnline));
      await _press(
        tester,
        find.text(s.readerSourceCount(s.globalSearchOnline, 1)),
      );
      expect(catalog.requests, [(testSource.id, 'Atlas', 1)]);
      expect(catalog.cancellations.single(), isFalse);
      await tester.enterText(find.byType(TextField), 'Orchard');
      await tester.pump(const Duration(milliseconds: 220));
      expect(catalog.cancellations.single(), isTrue);
      await tester.pumpAndSettle();
      final local = tester.widget<SourceBody>(find.byType(SourceBody));
      catalog.ready.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<SourceBody>(find.byType(SourceBody)), same(local));
      expect(_tile('Wild Orchard'), findsOneWidget);
      expect(_tile('shelf result 1'), findsNothing);
      expect(catalog.requests, [(testSource.id, 'Atlas', 1)]);
      expect(find.text(s.globalSearchOnline), findsOneWidget);
    },
  );

  testWidgets('opening one provider does not rescan the approved catalog', (
    tester,
  ) async {
    final registry = SourceRegistry(Store());
    final last = _ObservedProvider();
    final sources = [
      for (var i = 0; i < 1760; i++) _source('fixture.$i'),
      last,
    ];
    await registry.install(sources, null);
    final catalog = _Catalog()..blocked.addAll(sources.map((s) => s.id));
    final s = await _open(tester, registry, catalog);
    await _press(tester, find.text(s.globalSearchOnline));
    final consentReads = last.inspections;
    await _press(tester, find.text(s.deselectAll));
    await _press(tester, find.text(s.selectAll));
    expect(last.inspections, consentReads);
    expect(catalog.requests, isEmpty);
    await _press(
      tester,
      find.text(s.readerSourceCount(s.globalSearchOnline, sources.length)),
    );
    expect(catalog.requests, hasLength(3));
    final before = last.inspections;
    await _press(
      tester,
      find.widgetWithText(ChoiceChip, catalog.requests.first.$1),
    );
    expect(last.inspections, before);
    expect(catalog.requests, hasLength(3));
    await _press(tester, find.byTooltip(s.globalSearchStop));
    catalog.ready.complete();
    await tester.pumpAndSettle();
    expect(catalog.requests, hasLength(3));
    expect(_tile('An Atlas of Rain'), findsOneWidget);
  });

  testWidgets(
    'revoking one installation cancels the batch and discards late hits',
    (tester) async {
      final registry = SourceRegistry(Store());
      final sources = [
        testSource,
        _source('two'),
        _source('three'),
        _source('queued'),
      ];
      await registry.install(sources, null);
      final catalog = _Catalog()..blocked.addAll(sources.map((s) => s.id));
      final s = await _open(tester, registry, catalog);
      await _press(tester, find.text(s.globalSearchOnline));
      await _press(
        tester,
        find.text(s.readerSourceCount(s.globalSearchOnline, 4)),
      );
      expect(catalog.requests, hasLength(3));
      expect(catalog.cancellations.every((cancelled) => !cancelled()), isTrue);
      await registry.enable(testSource.id, false);
      await registry.enable(testSource.id, true);
      await tester.pump();
      expect(catalog.cancellations.every((cancelled) => cancelled()), isTrue);
      catalog.ready.complete();
      await tester.pumpAndSettle();
      expect(catalog.requests, hasLength(3));
      expect(find.text(s.globalSearchChanged), findsOneWidget);
      expect(_tile('shelf result 1'), findsNothing);
      expect(_tile('An Atlas of Rain'), findsOneWidget);
    },
  );

  testWidgets(
    'incognito keeps library search available without online approval',
    (tester) async {
      final registry = SourceRegistry(Store());
      await registry.install([testSource], null);
      final catalog = _Catalog();
      final s = await _open(tester, registry, catalog, incognito: true);
      expect(find.text(s.globalSearchOnline), findsNothing);
      expect(catalog.requests, isEmpty);
    },
  );
}
