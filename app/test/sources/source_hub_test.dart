import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/design/mira.dart';
import 'package:omnira/design/motion.dart' show LoadingSpinner;
import 'package:omnira/design/navigation.dart' show ReaderTab, SectionHeader;
import 'package:omnira/features/downloads/data/preview_downloads.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/sources_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures.dart';

final class _Installed implements SourceRepository, SourceArtwork, Catalog {
  final icons = <Source>[];
  final previews = <WasmRepoEntry>[];
  int reads = 0, browses = 0;
  Completer<List<InstalledSource>>? pending;
  Completer<List<RemoteBook>>? catalog;

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    browses++;
    if (catalog case final result?) return result.future;
    return const [];
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) =>
      throw StateError('unexpected details request');

  @override
  Future<String> read(Source source, RemoteChapter chapter) =>
      throw StateError('unexpected chapter request');
  @override
  Future<Uint8List?> sourceIcon(Source source) async {
    icons.add(source);
    return null;
  }

  @override
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry) async {
    previews.add(entry);
    return null;
  }

  List<InstalledSource> entries = [InstalledSource(testSource, null, true)];
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<List<InstalledSource>> load() async {
    reads++;
    if (pending case final read?) return read.future;
    if (failRead) {
      throw const SourceFailure(
        SourceIssue.unavailable,
        cause: 'private-path?token=hidden',
      );
    }
    return List.of(entries);
  }

  @override
  Future<void> save(List<InstalledSource> next) async {
    if (failWrite) {
      throw const SourceFailure(
        SourceIssue.unavailable,
        cause: 'private-path?token=hidden',
      );
    }
    entries = List.of(next);
  }
}

Future<void> _page(
  WidgetTester tester,
  SourceRegistry registry, {
  bool discover = false,
  String language = 'es',
  String query = '',
  int refresh = 0,
  SourceLibrary? downloads,
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    MaterialApp(
      builder: downloads == null
          ? null
          : (_, child) => DownloadScope(downloads: downloads, child: child!),
      locale: Locale(language),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: Scaffold(
        body: SourcesPage(
          discover: discover,
          registry: registry,
          searchQuery: query,
          refreshSignal: refresh,
          onSave: (_, _, _, {existing}) async {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<SourceRegistry> _openHub(WidgetTester tester, _Installed store) async {
  SharedPreferences.setMockInitialValues({});
  final registry = SourceRegistry(store);
  final library = PreviewLibrary(empty: true);
  final downloads = SourceLibrary(
    library,
    registry,
    store,
    PreviewDownloads(library),
  );
  addTearDown(downloads.dispose);
  await tester.pumpWidget(Omnira(library: library, downloads: downloads));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey(ReaderTab.sources)));
  await tester.pumpAndSettle();
  return registry;
}

Future<void> _remove(WidgetTester tester) async {
  await tester.tap(find.text(testSource.name).first);
  await tester.pumpAndSettle();
  expect(find.text('Ajustes de la fuente'), findsOneWidget);
  expect(find.text('Orígenes autorizados y SHA-256'), findsOneWidget);
  final action = find.text('Quitar fuente');
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
  expect(find.text('¿Quitar Online shelf?'), findsOneWidget);
  expect(
    find.text('Los libros sin conexión seguirán en tu biblioteca.'),
    findsOneWidget,
  );
}

InstalledSource _observed(
  String? health, {
  String? digest,
  bool enabled = true,
  List<String>? origins,
}) => InstalledSource(
  Source(
    id: testSource.id,
    name: testSource.name,
    base: testSource.base,
    language: testSource.language,
    version: testSource.version,
    origins: origins ?? testSource.origins,
    coverOrigins: testSource.coverOrigins,
    sha256: digest ?? testSource.sha256,
    orders: const [],
    healthState: health,
  ),
  null,
  enabled,
);

final class _ObservedSource extends Source {
  _ObservedSource(int i)
    : super(
        id: 'fixture.$i',
        name: 'Fixture $i',
        base: testSource.base,
        language: 'en',
        version: 1,
      );

  int inspections = 0;

  @override
  String get language {
    inspections++;
    return super.language;
  }
}

void main() {
  testWidgets('installed sources reuse filtered rows until the query changes', (
    tester,
  ) async {
    final sources = List.generate(1761, _ObservedSource.new);
    final store = _Installed()
      ..entries = [
        for (final source in sources) InstalledSource(source, null, true),
      ];
    final registry = SourceRegistry(store);
    await _page(tester, registry, discover: true, query: 'Fixture');
    expect(find.text(sources.last.name), findsNothing);
    final reads = sources.last.inspections;
    expect(reads, greaterThan(0));

    await _page(tester, registry, discover: true, query: ' FIXTURE ');
    expect(sources.last.inspections, reads);
    await tester.tap(find.byType(InputChip));
    await tester.pumpAndSettle();
    expect(sources.last.inspections, reads);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _page(tester, registry, discover: true, query: sources.last.name);
    expect(find.text(sources.last.name), findsOneWidget);
    expect(sources.last.inspections, greaterThan(reads));
    store.entries.removeLast();
    await registry.reload();
    await tester.pumpAndSettle();
    expect(find.text(sources.last.name), findsNothing);
  });

  testWidgets('source filters mount only visible language choices in RTL', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final store = _Installed()
      ..entries = [
        for (var i = 0; i < 200; i++)
          InstalledSource(
            Source(
              id: 'fixture.$i',
              name: 'Fixture $i',
              base: testSource.base,
              language: 'x-${i.toString().padLeft(3, '0')}',
              version: 1,
            ),
            null,
            true,
          ),
      ];
    final registry = SourceRegistry(store);
    await _page(tester, registry, discover: true, language: 'ar');
    final s = tester.element(find.byType(SourcesPage)).l10n;
    await tester.tap(find.byType(InputChip));
    await tester.pumpAndSettle();
    final last = find.textContaining('X-199', skipOffstage: false);
    expect(last, findsNothing);
    final field = find.text(s.language);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(last, findsNothing);
    final choice = find.widgetWithText(ListTile, 'X-001').last;
    expect(Directionality.of(tester.element(choice)), TextDirection.rtl);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    final apply = find.widgetWithText(FilledButton, s.apply);
    await tester.ensureVisible(apply);
    await tester.pumpAndSettle();
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(find.text('Fixture 1'), findsOneWidget);
    expect(find.text('Fixture 0'), findsNothing);
    expect(store.browses, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'language picker preserves the draft on Back and expires on reload',
    (tester) async {
      final registry = SourceRegistry(_Installed());
      await _page(tester, registry, discover: true);
      final s = tester.element(find.byType(SourcesPage)).l10n;
      await tester.tap(find.byType(InputChip));
      await tester.pumpAndSettle();
      final chip = find.widgetWithText(ChoiceChip, s.presetNovel);
      await tester.tap(chip);
      await tester.pumpAndSettle();

      Future<void> openLanguages() async {
        final field = find.text(s.language);
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        await tester.tap(field);
        await tester.pumpAndSettle();
      }

      await openLanguages();
      final option = find.text('${s.sourceInstallLanguage('en')} · EN');
      expect(option, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(option, findsNothing);
      expect(tester.widget<ChoiceChip>(chip).selected, isTrue);

      await openLanguages();
      await registry.reload();
      await tester.pumpAndSettle();
      expect(option, findsNothing);
      expect(find.text(s.sourceRecoveryUnavailable), findsWidgets);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester.widget<InputChip>(find.byType(InputChip)).selected,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('installed language headers are built near the viewport', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    final store = _Installed()
      ..entries = [
        for (var i = 0; i < 100; i++)
          InstalledSource(
            Source(
              id: 'fixture.$i',
              name: 'Fixture $i',
              base: testSource.base,
              language: 'x-${i.toString().padLeft(2, '0')}',
              version: 1,
            ),
            null,
            true,
          ),
      ];
    final registry = SourceRegistry(store);
    await _page(tester, registry, discover: true);
    final headers = find.byType(SectionHeader, skipOffstage: false);
    expect(find.text('Fixture 0'), findsOneWidget);
    expect(headers.evaluate().length, inInclusiveRange(1, 16));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -520));
    await tester.pumpAndSettle();
    expect(headers.evaluate().length, inInclusiveRange(1, 16));
    await _page(tester, registry, discover: true, query: 'Fixture 99');
    expect(tester.widget<SectionHeader>(headers).title, 'X-99');
    expect(find.text('Fixture 99'), findsOneWidget);
    expect(store.browses, 0);
  });

  testWidgets('Sources keeps Refresh directly usable inside side insets', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(380, 780);
    addTearDown(tester.view.reset);
    await _openHub(tester, _Installed());
    final page = find.byType(SourcesPage);
    final s = tester.element(page).l10n;
    expect(find.byTooltip(s.sourceHubRefresh), findsOneWidget);
    const insets = FakeViewPadding(left: 32, right: 28);
    tester.view.viewPadding = insets;
    tester.view.padding = insets;
    await tester.pumpAndSettle();
    expect(tester.getSize(page).width, 320);
    expect(find.byTooltip(s.sourceHubRefresh).hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip(s.sourceHubRefresh));
    await tester.pumpAndSettle();
    expect(find.byTooltip(s.sourceHubOptions).hitTestable(), findsOneWidget);
  });

  testWidgets('phone Refresh retries a failed registry and stays on empty', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    final store = _Installed()..failRead = true;
    await _openHub(tester, store);
    final s = tester.element(find.byType(SourcesPage)).l10n;
    final refresh = find.byTooltip(s.sourceHubRefresh).hitTestable();
    expect(find.text(s.sourceHubLoadFailed), findsOneWidget);
    expect(refresh, findsOneWidget);
    store.failRead = false;
    store.entries.clear();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text(s.sourceHubDiscover), findsOneWidget);
    expect(refresh, findsOneWidget);
    expect(store.browses, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('private Browse can close search before the keyboard retreats', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 320);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await _openHub(tester, _Installed());
    final page = find.byType(SourcesPage);
    final state = tester.state(page);
    final s = tester.element(page).l10n;
    await ReadingScope.maybeOf(tester.element(page))!.update(incognito: true);
    await tester.pumpAndSettle();
    final banner = find.byKey(const Key('incognito-banner'));
    await tester.tap(find.byTooltip(s.sourceHubSearch));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Online');
    final height = tester.getSize(banner).height;
    tester.view.viewInsets = FakeViewPadding(bottom: 320 - height - 56);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip(s.sourceHubRefresh).hitTestable(), findsOneWidget);
    final close = find.byTooltip(s.shelfCloseSearch).hitTestable();
    expect(close, findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(banner, findsOneWidget);
    expect(tester.widget<SourcesPage>(page).searchQuery, isEmpty);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.state(page), same(state));
    expect(find.text(s.sourceHubInstalled).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('landscape Sources keeps search usable above the keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 320);
    addTearDown(tester.view.reset);
    await _openHub(tester, _Installed());
    final page = find.byType(SourcesPage);
    final s = tester.element(page).l10n;
    final tabs = find.text(s.sourceHubInstalled);
    final state = tester.state(page);
    await tester.tap(find.byTooltip(s.sourceHubSearch));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Online');
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: 206);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tabs, findsNothing);
    expect(tester.getSize(page).height, greaterThan(0));
    expect(find.byTooltip(s.shelfCloseSearch).hitTestable(), findsOneWidget);
    expect(find.byTooltip(s.sourceHubRefresh).hitTestable(), findsOneWidget);
    expect(tester.widget<SourcesPage>(page).searchQuery, 'Online');

    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);
    expect(tester.state(page), same(state));
    expect(tester.widget<SourcesPage>(page).searchQuery, 'Online');
    expect(tester.takeException(), isNull);
  });

  testWidgets('installed row removes a source after direct confirmation', (
    tester,
  ) async {
    final store = _Installed();
    final registry = SourceRegistry(store);
    await _page(tester, registry, discover: true);
    final s = tester.element(find.byType(SourcesPage)).l10n;
    await tester.tap(find.byTooltip(s.sourceHubRemove));
    await tester.pumpAndSettle();
    expect(find.text(s.sourceHubRemoveTitle(testSource.name)), findsOneWidget);
    expect(store.entries, hasLength(1));
    await tester.tap(find.text(s.remove));
    await tester.pumpAndSettle();
    expect(store.entries, isEmpty);
    expect(store.browses, 0);
  });

  testWidgets(
    'the visible source menu reaches management without a long press',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final repo = Uri.https('sources.example.org', '/index.json');
      final store = _Installed()
        ..entries = [InstalledSource(testSource, repo, true)];
      final registry = SourceRegistry(store);
      await _page(tester, registry, discover: true);
      final s = tester.element(find.byType(SourcesPage)).l10n;
      expect(find.byTooltip(s.sourceHubPin), findsOneWidget);
      await tester.tap(find.byTooltip(s.sourceManagerActions(testSource.name)));
      await tester.pumpAndSettle();
      expect(find.text(s.sourceHubDisable(testSource.name)), findsOneWidget);
      expect(find.text(s.sourceHubRemove), findsOneWidget);
      final check = find.text(s.sourceHubCheck);
      await tester.ensureVisible(check);
      await tester.pumpAndSettle();
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(find.text(repo.toString()), findsOneWidget);
      expect(find.text(s.sourceInstallReview), findsOneWidget);
      expect(store.browses, 0);
      expect(registry.entries.single.enabled, isTrue);
    },
  );

  testWidgets('cached health refreshes in place and follows a browse return', (
    tester,
  ) async {
    final original = _observed('healthy');
    final store = _Installed()..entries = [original];
    final registry = SourceRegistry(store);
    await registry.load();
    final entries = registry.entries;
    var changes = 0;
    final sub = registry.changes.listen((_) => changes++);
    addTearDown(sub.cancel);
    final library = PreviewLibrary(empty: true);
    final downloads = SourceLibrary(
      library,
      registry,
      store,
      PreviewDownloads(library),
    );
    addTearDown(downloads.dispose);
    store.entries = [_observed('degraded')];
    await _page(tester, registry, discover: true, downloads: downloads);
    final s = tester.element(find.byType(SourcesPage)).l10n;
    expect(store.reads, 2);
    expect(store.browses, 0);
    expect(find.text(s.sourceHealthDegraded), findsOneWidget);
    await tester.tap(find.byType(InputChip));
    await tester.pumpAndSettle();
    final degraded = find.widgetWithText(ChoiceChip, s.sourceHealthDegraded);
    await tester.ensureVisible(degraded);
    await tester.pumpAndSettle();
    await tester.tap(degraded);
    await tester.pumpAndSettle();
    final apply = find.widgetWithText(FilledButton, s.apply);
    await tester.ensureVisible(apply);
    await tester.pumpAndSettle();
    await tester.tap(apply);
    await tester.pumpAndSettle();
    final catalog = store.catalog = Completer<List<RemoteBook>>();
    await tester.tap(find.text(testSource.name));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.loading);
    expect(find.byType(LoadingSpinner), findsOneWidget);
    expect(find.bySemanticsLabel(s.loading), findsWidgets);
    catalog.complete(const []);
    await tester.pumpAndSettle();
    expect(find.byType(Mira), findsNothing);
    expect(store.browses, 1);
    store.entries = [_observed('healthy')];
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(store.reads, 3);
    expect(find.text(s.noMatchesFound), findsOneWidget);
    expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.confused);
    await tester.tap(find.byTooltip(s.clearFilters));
    await tester.pumpAndSettle();
    expect(find.text(s.sourceHealthHealthy), findsWidgets);
    expect(registry.entries, same(entries));
    expect(registry.find(testSource.id), same(original));
    expect(changes, 0);
    expect(store.browses, 1);
  });

  testWidgets('refresh reuses loaded profiles and ignores older observations', (
    tester,
  ) async {
    final store = _Installed()..entries = [_observed('healthy')];
    final registry = SourceRegistry(store);
    await _page(tester, registry);
    final s = tester.element(find.byType(SourcesPage)).l10n;
    expect(store.reads, 1);
    final older = store.pending = Completer<List<InstalledSource>>();
    await _page(tester, registry, refresh: 1);
    store.pending = null;
    store.entries = [_observed(null)];
    await _page(tester, registry, refresh: 2);
    expect(store.reads, 3);
    older.complete([_observed('degraded')]);
    await tester.pumpAndSettle();
    expect(find.text(testSource.name), findsOneWidget);
    expect(find.text(s.sourceHealthHealthy), findsNothing);
    expect(find.text(s.sourceHealthDegraded), findsNothing);
    store.entries = [_observed('degraded')];
    await registry.reload();
    await _page(tester, registry, refresh: 3);
    expect(store.reads, 4);
    expect(find.text(s.sourceHealthDegraded), findsOneWidget);
  });

  test(
    'local observations require the same visible approved installation',
    () async {
      final original = _observed('healthy');
      final store = _Installed()..entries = [original];
      final registry = SourceRegistry(store);
      await registry.load();
      for (final changed in [
        _observed('degraded', digest: 'b' * 64),
        _observed('degraded', enabled: false),
        _observed('degraded', origins: const ['https://changed.example.org']),
      ]) {
        store.entries = [changed];
        expect(await registry.readHealth(), isEmpty);
      }
      final older = store.pending = Completer<List<InstalledSource>>();
      final read = registry.readHealth();
      store.pending = null;
      store.entries = [_observed('healthy')];
      await registry.reload();
      older.complete([_observed('degraded')]);
      expect(await read, isEmpty);
      expect(registry.entries.single, isNot(same(original)));
    },
  );

  testWidgets(
    'installed filters combine with search and do not expose hidden languages',
    (tester) async {
      tester.view.physicalSize = const Size(340, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      InstalledSource entry(
        String id,
        String language, {
        bool enabled = true,
        bool adult = false,
        String? health = 'degraded',
      }) => InstalledSource(
        Source(
          id: id,
          name: id,
          base: Uri.https('example.test', '/'),
          language: language,
          version: 1,
          adult: adult,
          supportedTypes: const ['movie', 'series', 'anime', 'audio'],
          healthState: health,
        ),
        null,
        enabled,
      );
      final store = _Installed()
        ..entries = [
          entry('screen.es', 'es'),
          entry('screen.en', 'en'),
          entry('screen.paused', 'es', enabled: false),
          entry('screen.unknown', 'es', health: null),
          entry('screen.hidden', 'ja', adult: true),
          entry('other', 'es'),
        ];
      await _page(
        tester,
        SourceRegistry(store),
        discover: true,
        query: 'screen',
      );
      final s = tester.element(find.byType(SourcesPage)).l10n;
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byType(InputChip));
      await tap(find.widgetWithText(ChoiceChip, s.providerSeries));
      await tap(find.text(s.language));
      expect(find.textContaining(s.sourceInstallLanguage('ja')), findsNothing);
      await tap(find.text('${s.sourceInstallLanguage('es')} · ES').last);
      await tap(find.widgetWithText(ChoiceChip, s.enabled));
      await tap(find.widgetWithText(ChoiceChip, s.sourceHealthDegraded));
      await tap(find.widgetWithText(FilledButton, s.apply));
      expect(find.text('screen.es'), findsOneWidget);
      expect(find.text('screen.en'), findsNothing);
      expect(find.text('screen.paused'), findsNothing);
      expect(find.text('screen.unknown'), findsNothing);
      expect(find.text('screen.hidden'), findsNothing);
      expect(find.text('other'), findsNothing);
      expect(find.textContaining(s.savedMediaAudio), findsOneWidget);
      expect(find.byTooltip(s.sourceHubPin), findsOneWidget);

      await tap(find.byType(InputChip));
      await tap(find.widgetWithText(ChoiceChip, s.presetNovel));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('screen.es'), findsOneWidget);
      await tap(find.byType(InputChip));
      await tap(find.widgetWithText(ChoiceChip, s.presetNovel));
      await tap(find.widgetWithText(FilledButton, s.apply));
      expect(find.text(s.noMatchesFound), findsOneWidget);
      await tap(find.byTooltip(s.clearFilters));
      expect(find.text('screen.en'), findsOneWidget);
      expect(find.text('other'), findsNothing);
      expect(find.text('screen.hidden'), findsNothing);
      expect(store.entries, hasLength(6));
    },
  );

  testWidgets(
    'a paused installation can be enabled in place and disabled from its sheet',
    (tester) async {
      final store = _Installed()
        ..entries = [
          InstalledSource(
            testSource,
            Uri.parse('https://sources.example.org/index.json'),
            false,
          ),
        ];
      final registry = SourceRegistry(store);
      await _page(tester, registry, discover: true);
      expect(find.text(testSource.name), findsOneWidget);
      expect(store.icons, isEmpty);
      expect(find.byType(Switch), findsOneWidget);
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(find.text('Ajustes de la fuente'), findsOneWidget);
      expect(store.icons, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(store.entries.single.enabled, isTrue);
      expect(store.icons, [testSource]);
      expect(find.byType(Switch), findsNothing);
      await tester.longPress(find.text(testSource.name));
      await tester.pumpAndSettle();
      final disable = find.text('Desactivar ${testSource.name}');
      expect(disable, findsOneWidget);
      await tester.ensureVisible(disable);
      await tester.pumpAndSettle();
      await tester.tap(disable);
      await tester.pumpAndSettle();
      expect(store.entries.single.enabled, isFalse);
      expect(find.byType(Switch), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'only enabled installed sources request local artwork in the row and management sheet',
    (tester) async {
      final store = _Installed()
        ..entries = [
          InstalledSource(
            testSource,
            Uri.parse('https://sources.example.org/index.json'),
            true,
          ),
        ];
      final registry = SourceRegistry(store);
      await _page(tester, registry);
      expect(store.icons, [testSource]);
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(store.icons, [testSource, testSource]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(store.icons, hasLength(2));
      expect(store.previews, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final installed in [false, true]) {
    final inventory = installed ? 'installed' : 'empty';
    testWidgets(
      'closing submitted source search restores the $inventory hub at 320 px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 920);
        addTearDown(tester.view.reset);
        final store = _Installed();
        if (!installed) store.entries.clear();
        final registry = await _openHub(tester, store);
        final snapshot = registry.entries;
        final page = find.byType(SourcesPage);
        final s = tester.element(page).l10n;
        final editor = find.byType(TextField);
        final search = find.byTooltip(s.sourceHubSearch);
        final manage = find.byTooltip(s.sourceManagerActions(testSource.name));
        const query = 'AbsentFixture266';
        await tester.tap(search);
        await tester.pumpAndSettle();
        await tester.tap(editor);
        await tester.pumpAndSettle();
        // An empty autofill hint list still creates a dormant web form.
        // Check the client configuration while the editor owns input.
        expect(tester.testTextInput.hasAnyClients, isTrue);
        expect(
          tester.testTextInput.setClientArgs!.containsKey('autofill'),
          isFalse,
        );
        tester.testTextInput.enterText(query);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(tester.widget<SourcesPage>(page).searchQuery, query);
        expect(manage, findsNothing);
        expect(
          find.text(
            installed ? s.sourceHubNoMatch(query) : s.sourceHubDiscover,
          ),
          findsOneWidget,
        );
        await tester.tap(find.byTooltip(s.shelfCloseSearch));
        await tester.pumpAndSettle();
        expect(tester.widget<SourcesPage>(page).searchQuery, isEmpty);
        expect(editor, findsNothing);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.textContaining(query), findsNothing);
        expect(find.byTooltip(s.globalSearch).hitTestable(), findsOneWidget);
        expect(search.hitTestable(), findsOneWidget);
        if (installed) {
          expect(manage.hitTestable(), findsOneWidget);
        } else {
          expect(find.text(s.sourceHubDiscover), findsOneWidget);
        }
        await tester.tap(search);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
        expect(registry.entries, same(snapshot));
        expect(store.browses, 0);
      },
    );
  }

  testWidgets(
    'narrow Sources refresh keeps approvals and only reviewed search goes online',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 780);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final store = _Installed();
      final registry = await _openHub(tester, store);
      final s = tester.element(find.byType(SourcesPage)).l10n;
      final snapshot = registry.entries;
      final reads = store.reads;
      expect(find.byTooltip(s.globalSearch).hitTestable(), findsOneWidget);
      expect(find.byTooltip(s.sourceHubSearch).hitTestable(), findsOneWidget);
      expect(find.byTooltip(s.sourceHubRefresh).hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip(s.sourceHubRefresh));
      await tester.pumpAndSettle();
      expect(registry.entries, same(snapshot));
      expect(store.reads, reads + 1);

      await tester.tap(find.byTooltip(s.sourceHubSearch));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'not-a-provider');
      await tester.pumpAndSettle();
      expect(find.text(testSource.name), findsNothing);
      await tester.tap(find.byTooltip(s.shelfCloseSearch));
      await tester.pumpAndSettle();
      expect(find.text(testSource.name), findsOneWidget);
      expect(store.browses, 0);

      await tester.tap(find.byTooltip(s.globalSearch));
      await tester.pumpAndSettle();
      expect(find.text(s.globalSearchHint), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Waves');
      expect(
        tester.testTextInput.setClientArgs!.containsKey('autofill'),
        isFalse,
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(store.browses, 0);
      await tester.tap(find.text(s.globalSearchOnline).first);
      await tester.pumpAndSettle();
      expect(find.text(s.globalSearchConsent), findsOneWidget);
      expect(store.browses, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(s.globalSearchConsent), findsNothing);
      expect(store.browses, 0);
      await tester.tap(find.text(s.globalSearchOnline).first);
      await tester.pumpAndSettle();
      expect(find.text(s.globalSearchConsent), findsOneWidget);
      expect(store.browses, 0);
      final approve = find.text(s.readerSourceCount(s.globalSearchOnline, 1));
      await tester.ensureVisible(approve);
      await tester.pumpAndSettle();
      await tester.tap(approve);
      await tester.pumpAndSettle();
      expect(store.browses, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Spanish Sources hub localizes both tabs, counts, search and menu',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'languageTag': 'es'});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        Omnira(library: PreviewLibrary(), preferences: prefs),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fuentes').last);
      await tester.pumpAndSettle();
      expect(find.text('Instaladas'), findsOneWidget);
      expect(find.bySemanticsLabel('Instaladas (0)'), findsOneWidget);
      expect(find.text('Disponibles'), findsOneWidget);
      expect(find.bySemanticsLabel('Disponibles'), findsOneWidget);
      expect(find.bySemanticsLabel('Disponibles (0)'), findsNothing);
      expect(find.text('Installed'), findsNothing);
      expect(find.text('Available'), findsNothing);
      expect(find.text('Encuentra tu próximo libro'), findsOneWidget);
      await tester.tap(find.byTooltip('Actualizar fuentes'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Buscar fuentes'));
      await tester.pumpAndSettle();
      expect(find.text('Buscar fuentes instaladas'), findsOneWidget);
      final editor = find.byType(TextField);
      const query = 'Consulta local';
      await tester.enterText(editor, query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(
        tester.widget<SourcesPage>(find.byType(SourcesPage)).searchQuery,
        query,
      );
      await tester.tap(find.text('Disponibles'));
      await tester.pumpAndSettle();
      expect(find.text('Buscar fuentes disponibles'), findsOneWidget);
      expect(editor, findsOneWidget);
      expect(tester.widget<TextField>(editor).controller!.text, isEmpty);
      expect(find.bySemanticsLabel('Disponibles'), findsOneWidget);
      expect(find.bySemanticsLabel('Disponibles (0)'), findsNothing);
      expect(find.bySemanticsLabel('Instaladas (0)'), findsOneWidget);
      await tester.tap(find.byTooltip('Cerrar búsqueda'));
      await tester.pumpAndSettle();
      final s = tester.element(find.byTooltip('Más opciones de fuentes')).l10n;
      expect(find.byTooltip(s.sourceHubRefresh), findsNothing);
      const add = 'Añadir repositorio';
      const file = 'Añadir fuente o archivo .wasm';
      final menuAdd = find.widgetWithText(PopupMenuItem<String>, add);
      final menuFile = find.widgetWithText(PopupMenuItem<String>, file);
      expect(find.text(add), findsOneWidget);
      expect(menuAdd, findsNothing);
      expect(find.text(file), findsNothing);
      expect(find.text(s.sourceInstallLocal), findsNothing);

      Future<void> openAndDismissRepository(Finder action) async {
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.text(s.sourceInstallUrl), findsOneWidget);
        expect(find.text(s.repositorySave), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text(s.repositorySave), findsNothing);
        expect(find.text(add).hitTestable(), findsOneWidget);
      }

      await openAndDismissRepository(find.text(add));
      await tester.tap(find.byTooltip('Más opciones de fuentes'));
      await tester.pumpAndSettle();
      expect(find.text(s.sourceHubSearchAll), findsNothing);
      expect(find.text(s.sourceBrowseSettings), findsOneWidget);
      expect(find.text(s.sourceMigrateFrom), findsOneWidget);
      expect(find.text('Repositorios'), findsWidgets);
      expect(find.text(file), findsOneWidget);
      expect(menuFile.hitTestable(), findsOneWidget);
      expect(tester.widget<PopupMenuItem<String>>(menuFile).enabled, isTrue);
      expect(menuAdd.hitTestable(), findsOneWidget);
      await openAndDismissRepository(menuAdd);
      expect(find.text(file), findsNothing);
      expect(find.bySemanticsLabel('Disponibles (0)'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a load error can be retried and removal needs confirmation in Spanish',
    (tester) async {
      final store = _Installed()..failRead = true;
      final registry = SourceRegistry(store);
      await _page(tester, registry);
      expect(find.text('No se pudieron cargar las fuentes.'), findsOneWidget);
      expect(find.textContaining('private-path'), findsNothing);
      expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.offline);
      store.failRead = false;
      final retry = store.pending = Completer<List<InstalledSource>>();
      await tester.tap(find.text('Reintentar'));
      await tester.pump();
      expect(find.text('Reintentar'), findsNothing);
      expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.loading);
      expect(find.byType(LoadingSpinner), findsOneWidget);
      expect(store.reads, 2);
      store.pending = null;
      retry.complete(store.entries);
      await tester.pumpAndSettle();
      expect(find.text('Inglés'), findsOneWidget);
      await _remove(tester);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(store.entries, hasLength(1));
      await _remove(tester);
      await tester.tap(find.text('Quitar'));
      await tester.pumpAndSettle();
      expect(store.entries, isEmpty);
      expect(find.text('Añade tu primera fuente'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an old removal dialog cannot remove a new installation of the same ID',
    (tester) async {
      final store = _Installed();
      final registry = SourceRegistry(store);
      await _page(tester, registry);
      await _remove(tester);
      final replacement = InstalledSource(testSource, null, true);
      store.entries = [replacement];
      await registry.reload();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Quitar'));
      await tester.pumpAndSettle();
      expect(store.entries.single, same(replacement));
      expect(find.textContaining('Este paquete ha cambiado'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed source change keeps enabled state and hides the provider error',
    (tester) async {
      final store = _Installed()..failWrite = true;
      await _page(tester, SourceRegistry(store));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(store.entries.single.enabled, isTrue);
      expect(
        find.text('No se pudo cambiar el estado de la fuente.'),
        findsOneWidget,
      );
      expect(find.textContaining('private-path'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Persian sources expose localized pin actions and language headings',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _page(
        tester,
        SourceRegistry(_Installed()),
        discover: true,
        language: 'fa',
      );
      expect(find.text('انگلیسی'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.text('انگلیسی'))),
        TextDirection.rtl,
      );
      await tester.tap(find.byTooltip('سنجاق کردن منبع'));
      await tester.pumpAndSettle();
      expect(find.text('سنجاق‌شده‌ها'), findsOneWidget);
      expect(find.byTooltip('برداشتن سنجاق منبع'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );
}
