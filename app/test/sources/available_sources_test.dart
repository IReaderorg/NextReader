import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/downloads/data/preview_downloads.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/preferences/presentation/reader_controls.dart';
import 'package:omnira/features/sources/data/repositories/preferences.dart';
import 'package:omnira/features/sources/data/source_pins_store.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/repositories/directory.dart';
import 'package:omnira/features/sources/domain/repositories/releases.dart';
import 'package:omnira/features/sources/domain/repositories/updates.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/domain/webview_handoff.dart';
import 'package:omnira/features/sources/presentation/add_source_page.dart';
import 'package:omnira/features/sources/presentation/available_sources_view.dart';
import 'package:omnira/features/sources/presentation/repositories/repositories_page.dart';
import 'package:omnira/features/sources/presentation/source_install_controls.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart' show tapVisible;

final class _MemoryRepoStore implements RepositoryStore {
  _MemoryRepoStore(this.pins);
  List<RepositoryPin> pins;

  @override
  Future<List<RepositoryPin>> load() async => List.of(pins);

  @override
  Future<void> save(List<RepositoryPin> next) async {
    pins = List.of(next);
  }
}

final class _FakeBackend implements WasmSourceBackend, SourceArtwork {
  final icons = <(Uri, WasmRepoEntry)>[];
  @override
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry) async {
    icons.add((repository, entry));
    return null;
  }

  @override
  Future<Uint8List?> sourceIcon(Source source) async => null;

  final List<InstalledSource> installed = [];
  WasmRepoIndex? index;
  bool failLoad = false;
  bool failRefresh = false;
  Future<void>? pendingInstall;
  SourceIssue? installFailure;
  final browsed = <Source>[];
  final requests = <String>[];
  final fetches = <Uri>[];

  @override
  Future<List<InstalledSource>> load() async {
    if (failLoad) {
      throw const SourceFailure(
        SourceIssue.unavailable,
        cause: 'private-path?token=private',
      );
    }
    return List.of(installed);
  }

  @override
  Future<void> save(List<InstalledSource> entries) async {
    installed
      ..clear()
      ..addAll(entries);
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {}

  @override
  Future<void> uninstall(String id) async {
    installed.removeWhere((e) => e.source.id == id);
  }

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async {
    fetches.add(url);
    if (failRefresh) {
      throw const SourceFailure(
        SourceIssue.network,
        cause: 'private repository detail',
      );
    }
    return index ??
        const WasmRepoIndex(repoVersion: 1, name: 'Test Repo', sources: []);
  }

  @override
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes) =>
      throw UnimplementedError();

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async {
    requests.add(entry.id);
    if (installFailure case final issue?) throw SourceFailure(issue);
    if (pendingInstall case final pending?) await pending;
    final source = Source(
      id: entry.id,
      name: entry.name,
      base: Uri.parse(approvedOrigins.first),
      language: entry.language,
      version: entry.version,
      adult: entry.adult,
      sha256: entry.sha256,
      origins: approvedOrigins,
      coverOrigins: coverOrigins,
      description: entry.description,
      supportedTypes: entry.supportedTypes,
    );
    installed.removeWhere((e) => e.source.id == source.id);
    installed.add(InstalledSource(source, repository, true));
    return source;
  }

  @override
  Future<Source> installLocalWasm(
    Uint8List bytes, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  }) => throw UnimplementedError();

  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => const [];

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    browsed.add(source);
    return const [];
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async => (
    book: book,
    genres: null,
    publicationStatus: null,
    summary: '',
    chapters: const <RemoteChapter>[],
  );

  @override
  Future<String> read(Source source, RemoteChapter chapter) async => '';

  @override
  Future<Uint8List> fetchCover(Source source, Uri image) async => Uint8List(0);

  @override
  Future<List<SourceSetting>> getSettings(String sourceId) async => const [];

  @override
  Future<void> setSetting(String sourceId, String key, String value) async {}

  @override
  Future<void> mergeCookies(
    String sourceId,
    List<HarvestedCookie> cookies,
  ) async {}
}

final class _ManagedBackend extends _FakeBackend
    implements RepositoryPolicyStore {
  final policyReads = <Uri>[];
  final screenshots = <int>[];
  String? childMirror;

  @override
  Future<RepositoryPolicy> repositoryPolicy(Uri url) async {
    policyReads.add(url);
    return (
      revision: 'review',
      channel: 'stable',
      publicKey: null,
      mirrorUrl: url.path == '/comics/index.json' ? childMirror : null,
      packages: const <PackagePreference>[],
    );
  }

  @override
  Future<void> configureRepository(
    Uri url,
    RepositoryPolicy policy, {
    required bool Function() approved,
  }) => throw StateError('Unexpected policy change');

  @override
  Future<void> forgetRepository(Uri url) =>
      throw StateError('Unexpected repository removal');

  @override
  Future<Uint8List> repositoryScreenshot(
    RepositoryRelease release,
    int index, {
    required bool Function() approved,
  }) async {
    screenshots.add(index);
    return Uint8List(0);
  }
}

Future<void> _approveRefresh(
  WidgetTester tester,
  _FakeBackend backend,
  Uri repository,
) async {
  final labels = tester.element(find.byType(AvailableSourcesView)).l10n;
  expect(backend.fetches, isEmpty);
  expect(find.textContaining(repository.origin), findsOneWidget);
  expect(find.text(labels.repoReleaseContact), findsOneWidget);
  expect(backend.icons, isEmpty);
  expect(backend.requests, isEmpty);
  await tester.ensureVisible(find.text(labels.sourceInstallReview));
  await tester.tap(find.text(labels.sourceInstallReview));
  await tester.pumpAndSettle();
  expect(backend.fetches, [repository]);
}

Future<(_FakeBackend, SourceRegistry, List<WasmRepoEntry>)> _mountUpdates(
  WidgetTester tester, {
  List<WasmRepoEntry> additional = const [],
  List<WasmRepoEntry> uninstalled = const [],
  bool offerBrowse = false,
  bool includeAdult = true,
  ValueChanged<List<AvailableSourceItem>?>? onCatalogChanged,
}) async {
  final backend = _FakeBackend();
  final registry = SourceRegistry(backend);
  final repo = Uri.parse('https://sources.example.org/index.json');
  final updates = [
    for (final adult in [false, true])
      WasmRepoEntry(
        id: adult ? 'example.restricted' : 'example.safe',
        name: adult ? 'Restricted source' : 'Public source',
        language: 'en',
        version: 2,
        abi: supportedWasmAbi,
        adult: adult,
        supportedTypes: const ['manga', 'manhwa', 'manhua'],
        origins: [
          adult ? 'https://age.example.org' : 'https://public.example.org',
        ],
        coverOrigins: [
          adult
              ? 'https://age-images.example.org'
              : 'https://public-images.example.org',
        ],
        wasmUrl: 'https://sources.example.org/source.wasm',
        sha256: (adult ? 'b' : 'a') * 64,
      ),
    ...additional,
  ];
  backend.index = WasmRepoIndex(
    repoVersion: 1,
    name: 'Catalog',
    sources: [...updates, ...uninstalled],
  );
  for (final entry in updates) {
    if (entry.adult && !includeAdult) continue;
    backend.installed.add(
      InstalledSource(
        Source(
          id: entry.id,
          name: entry.name,
          language: entry.language,
          version: 1,
          base: Uri.parse(entry.origins.first),
          adult: entry.adult,
          sha256: entry.version == 1 ? entry.sha256 : 'c' * 64,
        ),
        repo,
        true,
      ),
    );
  }
  if (includeAdult) await registry.setShowAdult(true);
  final directory = RepositoryDirectory(
    _MemoryRepoStore([RepositoryPin(name: 'Catalog', url: repo.toString())]),
    fetchIndex: backend.fetchRepositoryIndex,
  );
  final library = PreviewLibrary(empty: true);
  final downloads = SourceLibrary(
    library,
    registry,
    backend,
    PreviewDownloads(library),
  );
  addTearDown(downloads.dispose);
  if (offerBrowse) SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    MaterialApp(
      builder: (_, child) => DownloadScope(downloads: downloads, child: child!),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: Scaffold(
        body: AvailableSourcesView(
          directory: directory,
          registry: registry,
          backend: backend,
          onCatalogChanged: onCatalogChanged,
          onSave: offerBrowse ? (_, _, _, {existing}) async {} : null,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await _approveRefresh(tester, backend, repo);
  return (backend, registry, updates);
}

final class _ObservedEntry extends WasmRepoEntry {
  _ObservedEntry(int i)
    : super(
        id: 'fixture.$i',
        name: 'Fixture $i',
        language: 'en',
        version: 1,
        abi: 1,
        adult: i == 1760,
        origins: const ['https://fixture.example.org'],
        coverOrigins: const [],
        wasmUrl: 'https://fixture.example.org/$i.wasm',
        sha256: 'a' * 64,
      );

  int inspections = 0;

  @override
  bool get requiresAdultAccess {
    inspections++;
    return super.requiresAdultAccess;
  }
}

void main() {
  testWidgets(
    'available sources reuse a reviewed list until the query changes',
    (tester) async {
      final backend = _FakeBackend();
      final registry = SourceRegistry(backend);
      await registry.setShowAdult(true);
      final pin = RepositoryPin(
        name: 'Fixtures',
        url: 'https://fixture.example.org/index.json',
      );
      final directory = RepositoryDirectory(
        _MemoryRepoStore([pin]),
        fetchIndex: backend.fetchRepositoryIndex,
      );
      final entries = List.generate(1761, _ObservedEntry.new);
      final index = WasmRepoIndex(
        repoVersion: 1,
        name: pin.name,
        sources: entries,
      );
      final reviewed = [
        for (final entry in entries)
          AvailableSourceItem(repository: pin, index: index, entry: entry),
      ];
      Future<void> showQuery(String query) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: AvailableSourcesView(
                directory: directory,
                registry: registry,
                backend: backend,
                initialCatalog: reviewed,
                searchQuery: query,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await showQuery('Fixture');
      expect(find.text(entries.last.name), findsNothing);
      final reads = entries.last.inspections;
      expect(reads, greaterThan(0));
      await showQuery(' FIXTURE ');
      expect(entries.last.inspections, reads);
      await showQuery(entries.last.name);
      expect(find.text(entries.last.name), findsOneWidget);
      expect(entries.last.inspections, greaterThan(reads));
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      expect(find.text(entries.last.name), findsNothing);
      expect(backend.fetches, isEmpty);
    },
  );

  group('split repository reviews', () {
    final root = Uri.https('catalog.example.org', '/index.json');
    final child = root.resolve('comics/index.json');
    // These refresh scenarios start with previously contacted repositories.
    RepositoryPin knownPin(String name, Uri url) => RepositoryPin(
      name: name,
      url: url.toString(),
      checkedAt: DateTime.utc(2025),
      count: 0,
    );
    final pin = knownPin('My catalog', root);

    WasmRepoEntry row(
      String id, {
      bool cached = false,
      bool previous = false,
      Uri? publisher,
      Uri? contributor,
      bool held = false,
      bool signed = true,
      String? digest,
    }) => WasmRepoEntry(
      id: 'example.$id',
      name: id,
      language: 'en',
      version: previous ? 1 : 2,
      abi: supportedWasmAbi,
      adult: false,
      origins: const ['https://content.example.org'],
      coverOrigins: const ['https://images.example.org'],
      wasmUrl: '',
      sha256: digest ?? 'b' * 64,
      iconUrl: 'https://catalog.example.org/icon.png',
      cachedOnly: cached,
      childIndexUrl: contributor?.toString(),
      release: (
        repository: publisher ?? root,
        receipt: cached ? '' : 'review-$id',
        signed: signed,
        channel: 'stable',
        size: 128,
        maintenance: 'active',
        changelog: '',
        replacements: const [],
        dependencies: const [],
        screenshots: cached ? const [] : const ['preview'],
        previous: previous,
        held: held,
        compatible: !cached,
      ),
    );

    WasmRepoIndex review(
      List<WasmRepoEntry> rows, {
      bool partial = false,
      int count = 4,
    }) => WasmRepoIndex(
      repoVersion: 1,
      name: 'Published title',
      sources: rows,
      indexCount: count,
      partial: partial,
      review: (
        channel: 'stable',
        signed: true,
        unchanged: false,
        sequence: '9',
      ),
    );

    InstalledSource installed(WasmRepoEntry old, Uri owner) => InstalledSource(
      Source(
        id: old.id,
        name: old.name,
        base: Uri.parse(old.origins.single),
        language: old.language,
        version: 1,
        sha256: 'a' * 64,
      ),
      owner,
      true,
    );

    test('a legacy pin saves 1683 current entries and reopens as one pin', () async {
      SharedPreferences.setMockInitialValues({
        RepositoryPreferences.key:
            '[{"name":"My catalog","url":"$root","enabled":true,"checked":1,"count":500}]',
      });
      const store = RepositoryPreferences();
      final contributors = [
        null,
        root.resolve('novels/index.json'),
        root.resolve('video/index.json'),
        child,
      ];
      final combined = review([
        for (var i = 0; i < 1683; i++)
          row('item$i', cached: i >= 1500, contributor: contributors[i ~/ 500]),
        row('item0', previous: true),
      ], partial: true);
      final backend = _FakeBackend()..index = combined;
      RepositoryDirectory open() =>
          RepositoryDirectory(store, fetchIndex: backend.fetchRepositoryIndex);
      final directory = open();
      await directory.load();
      final old = directory.pins.single;
      expect(old.indexCount, 1);
      expect(old.partial, isFalse);
      final report = await directory.refresh(old);
      expect(report.pin.count, 1683);
      expect(report.index, same(combined));
      expect(directory.active(old), isFalse);
      await directory.setEnabled(report.pin, false);
      final reopened = open();
      await reopened.load();
      final saved = reopened.pins.single;
      expect(saved.name, pin.name);
      expect(saved.url, root);
      expect(saved.enabled, isFalse);
      expect(saved.indexCount, 4);
      expect(saved.count, 1683);
      expect(saved.partial, isTrue);
      expect(
        saved.checkedAt!.millisecondsSinceEpoch,
        report.pin.checkedAt!.millisecondsSinceEpoch,
      );
      expect(backend.fetches, [root]);
      final raw = (await SharedPreferences.getInstance()).getString(
        RepositoryPreferences.key,
      )!;
      for (final contributor in contributors.whereType<Uri>()) {
        expect(raw, isNot(contains(contributor.toString())));
      }
      expect(raw, isNot(contains('review-')));

      await reopened.setEnabled(saved, true);
      final active = reopened.pins.single;
      backend.index = review(combined.sources, count: 3);
      await expectLater(
        reopened.refresh(active),
        throwsA(isA<SourceFailure>()),
      );
      expect(reopened.pins.single, same(active));
      expect((await store.load()).single.count, 1683);
      backend.index = const WasmRepoIndex(
        repoVersion: 1,
        name: 'Legacy',
        sources: [],
      );
      final single = await reopened.refresh(active);
      expect(single.pin.indexCount, 1);
      expect(single.pin.partial, isFalse);
      expect(single.pin.count, 0);
      expect(single.pin.name, pin.name);
    });

    test('a count needs a checked pin and stays bounded per index', () {
      expect(
        () =>
            RepositoryPin(name: pin.name, url: root.toString(), indexCount: 4),
        throwsA(isA<SourceFailure>()),
      );
      for (final (indexes, count) in [
        (0, 1),
        (1, 501),
        (2, 1001),
        (4, 2001),
        (5, 1),
      ]) {
        expect(
          () => RepositoryPin(
            name: pin.name,
            url: root.toString(),
            indexCount: indexes,
            checkedAt: DateTime.utc(2026),
            count: count,
          ),
          throwsA(isA<SourceFailure>()),
        );
      }
      final cached = row('cached', cached: true);
      expect(cached.installable, isFalse);
      expect(
        const FindRepositoryUpdates()(root, review([cached]), [
          installed(cached, root),
        ]),
        isEmpty,
      );
    });

    Widget app(Widget page) => MaterialApp(
      locale: const Locale('es'),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: page,
    );

    testWidgets(
      'manual child and group use one review without hiding another publisher',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(640, 1250));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final other = root.resolve('independent/index.json');
        final direct = row('Matched', publisher: child);
        final independent = row('Matched', publisher: other);
        final refreshed = row('Returned', publisher: child);
        final grouped = row('New in group', contributor: child);
        final backend = _FakeBackend()..installed.add(installed(direct, child));
        final registry = SourceRegistry(backend);
        final directory = RepositoryDirectory(
          _MemoryRepoStore([
            pin,
            knownPin('Child', child),
            knownPin('Independent', other),
          ]),
          fetchIndex: (uri) async {
            if (uri == root) {
              return review([
                row(direct.name, contributor: child),
                row(refreshed.name, contributor: child, cached: true),
                grouped,
              ], partial: true);
            }
            if (uri == child) {
              return review([
                direct,
                refreshed,
                row(grouped.name, publisher: child),
              ], count: 1);
            }
            expect(uri, other);
            return review([independent], count: 1);
          },
        );
        List<AvailableSourceItem>? catalog;
        await tester.pumpWidget(
          app(
            Scaffold(
              body: AvailableSourcesView(
                registry: registry,
                directory: directory,
                backend: backend,
                onCatalogChanged: (items) => catalog = items,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final s = tester.element(find.byType(AvailableSourcesView)).l10n;
        expect(
          catalog!.map((item) => item.entry),
          unorderedEquals([direct, independent, refreshed, grouped]),
        );
        for (final item in catalog!) {
          expect(item.entry.release!.repository, item.repository.url);
        }
        expect(find.text(direct.name), findsNWidgets(2));
        expect(find.text(grouped.name), findsOneWidget);
        expect(find.text(refreshed.name), findsOneWidget);
        await tapVisible(tester, find.text(s.update));
        expect(backend.requests, [direct.id]);
        expect(registry.find(direct.id)!.repository, child);
        expect(directory.pins.map((p) => p.url), [root, child, other]);
      },
    );

    testWidgets(
      'different trust, policy or release bytes keep both explicit choices',
      (tester) async {
        final grouped = [
          for (final name in ['Signing', 'Held', 'Digest'])
            row(name, contributor: child),
        ];
        final direct = [
          row('Signing', publisher: child, signed: false),
          row('Held', publisher: child, held: true),
          row('Digest', publisher: child, digest: 'c' * 64),
        ];
        final directory = RepositoryDirectory(
          _MemoryRepoStore([pin, knownPin('Child', child)]),
          fetchIndex: (url) async =>
              url == child ? review(direct, count: 1) : review(grouped),
        );
        final backend = _FakeBackend();
        List<AvailableSourceItem>? catalog;
        await tester.pumpWidget(
          app(
            Scaffold(
              body: AvailableSourcesView(
                registry: SourceRegistry(backend),
                directory: directory,
                backend: backend,
                onCatalogChanged: (items) => catalog = items,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(catalog!.map((item) => item.entry), [...grouped, ...direct]);
        expect(backend.requests, isEmpty);
      },
    );

    testWidgets(
      'different mirrors keep separate reviews for identical releases',
      (tester) async {
        final backend = _ManagedBackend()
          ..childMirror = 'https://mirror.example.org/comics/index.json';
        final merged = review([
          row('One', contributor: child),
          row('Two', contributor: child),
        ]);
        final manual = review([
          row('One', publisher: child),
          row('Two', publisher: child),
        ], count: 1);
        final directory = RepositoryDirectory(
          _MemoryRepoStore([pin, knownPin('Child', child)]),
          fetchIndex: (url) async => url == child ? manual : merged,
        );
        List<AvailableSourceItem>? catalog;
        await tester.pumpWidget(
          app(
            Scaffold(
              body: AvailableSourcesView(
                registry: SourceRegistry(backend),
                directory: directory,
                backend: backend,
                onCatalogChanged: (items) => catalog = items,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(catalog!.map((item) => item.entry), [
          ...merged.sources,
          ...manual.sources,
        ]);
        expect(backend.policyReads, unorderedEquals([root, child]));
        backend.childMirror = null;
        backend.policyReads.clear();
        final s = tester.element(find.byType(AvailableSourcesView)).l10n;
        await tapVisible(tester, find.byTooltip(s.sourceInstallRefresh));
        expect(catalog!.map((item) => item.entry), merged.sources);
        expect(backend.policyReads, unorderedEquals([root, child]));
        expect(backend.requests, isEmpty);
      },
    );

    testWidgets('Available keeps fresh grants and disables only stale rows', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(640, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final cached = row('Retained', cached: true);
      final fresh = row('Current');
      final backend = _FakeBackend()
        ..index = review([cached, fresh], partial: true)
        ..installed.add(installed(cached, root));
      final registry = SourceRegistry(backend);
      final directory = RepositoryDirectory(
        _MemoryRepoStore([pin]),
        fetchIndex: backend.fetchRepositoryIndex,
      );
      List<AvailableSourceItem>? catalog;
      Widget page(int tick) => app(
        Scaffold(
          body: AvailableSourcesView(
            registry: registry,
            directory: directory,
            backend: backend,
            refreshSignal: tick,
            onCatalogChanged: (value) => catalog = value,
          ),
        ),
      );
      await tester.pumpWidget(page(0));
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      expect(find.text(s.sourceInstallPartial(pin.name)), findsOneWidget);
      expect(catalog!.map((item) => item.entry), [cached, fresh]);
      final retained = find.widgetWithText(ListTile, cached.name);
      expect(tester.widget<ListTile>(retained).onTap, isNull);
      expect(find.text(s.update), findsNothing);
      expect(find.byTooltip(s.repoReleasePackage), findsNothing);
      expect(backend.icons, [(root, fresh)]);
      await tapVisible(tester, find.text(s.install));
      expect(backend.requests, [fresh.id]);
      final saved = registry.find(fresh.id)!;
      expect(saved.repository, root);
      expect(saved.source.origins, fresh.origins);
      expect(saved.source.coverOrigins, fresh.coverOrigins);

      backend.failRefresh = true;
      await tester.pumpWidget(page(1));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(s.sourceInstallWarning(pin.name)),
        findsOneWidget,
      );
      expect(find.textContaining('private repository detail'), findsNothing);
      expect(catalog, isNull);
      for (final entry in [cached, fresh]) {
        final tile = find.widgetWithText(ListTile, entry.name);
        expect(tester.widget<ListTile>(tile).onTap, isNull);
      }
      expect(backend.icons, [(root, fresh)]);
      expect(backend.requests, [fresh.id]);
      backend
        ..failRefresh = false
        ..index = review([row(cached.name), fresh]);
      await tapVisible(tester, find.byTooltip(s.sourceInstallRefresh));
      expect(find.text(s.update), findsOneWidget);
      expect(find.text(s.sourceInstallPartial(pin.name)), findsNothing);
      expect(backend.fetches, [root, root, root]);
    });

    testWidgets(
      'review shows retained releases without fetching their artwork',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(640, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final cached = row('Retained', cached: true);
        final fresh = row('New');
        final backend = _ManagedBackend()
          ..index = review([cached, fresh], partial: true);
        final registry = SourceRegistry(backend);
        final directory = RepositoryDirectory(
          _MemoryRepoStore([pin]),
          fetchIndex: backend.fetchRepositoryIndex,
        );
        await tester.pumpWidget(
          app(
            AddSourcePage(
              registry: registry,
              directory: directory,
              backend: backend,
              repository: root,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final s = tester.element(find.byType(AddSourcePage)).l10n;
        final status = find.byType(SourceInstallError);
        expect(find.text(s.sourceInstallPartial(pin.name)), findsOneWidget);
        expect(find.text(s.install), findsOneWidget);
        expect(find.byTooltip(s.repoReleasePackage), findsNothing);
        expect(backend.icons, [(root, fresh)]);
        await tapVisible(tester, find.text(cached.name));
        expect(find.text(s.repoReleaseScreenshot), findsNothing);
        expect(backend.screenshots, isEmpty);
        expect(backend.policyReads, isEmpty);
        expect(backend.requests, isEmpty);
        backend.failRefresh = true;
        await tapVisible(
          tester,
          find.descendant(of: status, matching: find.text(s.tryAgain)),
        );
        expect(find.text(s.install), findsNothing);
        expect(find.text(cached.name), findsOneWidget);
        expect(find.text(fresh.name), findsOneWidget);
        expect(backend.icons, [(root, fresh)]);
        backend
          ..failRefresh = false
          ..index = review([row('Refreshed')]);
        await tapVisible(
          tester,
          find.descendant(of: status, matching: find.byType(TextButton)),
        );
        expect(status, findsNothing);
        expect(find.text('Refreshed'), findsOneWidget);
        expect(find.text(cached.name), findsNothing);
        expect(directory.pins.single.url, root);
        expect(backend.fetches, [root, root, root]);
        expect(backend.requests, isEmpty);
      },
    );

    testWidgets('an incomplete report never claims every package is current', (
      tester,
    ) async {
      final backend = _FakeBackend()..index = review([], partial: true);
      final opened = <WasmRepoIndex?>[];
      final directory = RepositoryDirectory(
        _MemoryRepoStore([pin]),
        fetchIndex: backend.fetchRepositoryIndex,
      );
      await tester.pumpWidget(
        app(
          RepositoriesPage(
            registry: SourceRegistry(backend),
            directory: directory,
            review: (_, url, index) async {
              expect(url, root);
              opened.add(index);
              return false;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(RepositoriesPage)).l10n;
      await tapVisible(tester, find.byTooltip(s.repositoryRefresh(pin.name)));
      expect(find.text(s.sourceInstallPartial(pin.name)), findsOneWidget);
      expect(find.text(s.repositoryCurrent), findsNothing);
      backend.index = review([row('Now visible')]);
      await tapVisible(tester, find.text(s.tryAgain));
      expect(find.text(s.repositoryCurrent), findsOneWidget);
      expect(find.text(s.sourceInstallPartial(pin.name)), findsNothing);
      expect(backend.fetches, [root, root]);

      backend.failRefresh = true;
      await tapVisible(tester, find.byTooltip(s.repositoryRefresh(pin.name)));
      expect(find.text(s.repositoryCurrent), findsNothing);
      await tapVisible(tester, find.text(s.repositoryReviewAll));
      final retained = opened.single!;
      expect(retained.indexCount, 4);
      expect(retained.current.single.name, 'Now visible');
      expect(retained.current.single.cachedOnly, isTrue);
      expect(retained.current.single.installable, isFalse);
      expect(retained.current.single.release!.repository, root);
      expect(backend.fetches, [root, root, root]);
    });
  });

  testWidgets('a multi-repository refresh still reviews every host', (
    tester,
  ) async {
    final backend = _FakeBackend();
    final pins = [
      for (final name in ['one', 'two'])
        RepositoryPin(name: name, url: 'https://$name.example.org/index.json'),
    ];
    final directory = RepositoryDirectory(
      _MemoryRepoStore(pins),
      fetchIndex: backend.fetchRepositoryIndex,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: AvailableSourcesView(
            directory: directory,
            registry: SourceRegistry(backend),
            backend: backend,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(AvailableSourcesView)).l10n;
    await tester.tap(find.byTooltip(s.sourceInstallRefresh));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    for (final pin in pins) {
      expect(
        find.descendant(
          of: dialog,
          matching: find.textContaining(pin.url.origin),
        ),
        findsOneWidget,
      );
    }
    expect(backend.fetches, isEmpty);
    await tester.tap(
      find.descendant(of: dialog, matching: find.text(s.refresh)),
    );
    await tester.pumpAndSettle();
    expect(backend.fetches, pins.map((pin) => pin.url));
  });

  testWidgets('adding a repository is local until review is requested', (
    tester,
  ) async {
    final backend = _FakeBackend();
    final directory = RepositoryDirectory(
      _MemoryRepoStore([]),
      fetchIndex: backend.fetchRepositoryIndex,
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: AvailableSourcesView(
            directory: directory,
            registry: SourceRegistry(backend),
            backend: backend,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(AvailableSourcesView)).l10n;
    expect(backend.fetches, isEmpty);
    expect(backend.icons, isEmpty);
    expect(backend.requests, isEmpty);
    // Advanced file actions belong to the Browse overflow menu.
    expect(find.text(s.sourceInstallLocal), findsNothing);
    await tester.tap(find.text(s.repositoryAdd));
    await tester.pumpAndSettle();
    const address = 'https://sources.example.org/index.json';
    await tester.enterText(find.byType(TextField).first, 'Catálogo');
    await tester.enterText(find.byType(TextField).last, address);
    final save = find.text(s.repositorySave);
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(directory.pins.single.url, Uri.parse(address));
    expect(backend.icons, isEmpty);
    expect(find.byType(AvailableSourcesView), findsOneWidget);
    expect(backend.fetches, isEmpty);
    expect(backend.requests, isEmpty);
    expect(find.text(address), findsOneWidget);
    await tester.tap(find.text(s.sourceInstallReview));
    await tester.pumpAndSettle();
    expect(backend.fetches, [Uri.parse(address)]);
    expect(backend.requests, isEmpty);
  });

  testWidgets(
    'Available keeps installed rows and removes only the reviewed ID',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(480, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      List<AvailableSourceItem>? reviewed;
      final (backend, registry, entries) = await _mountUpdates(
        tester,
        includeAdult: false,
        onCatalogChanged: (items) => reviewed = items,
        additional: [
          for (var i = 1; i <= 3; i++)
            WasmRepoEntry(
              id: 'example.current$i',
              name: 'Current $i',
              language: 'en',
              version: 1,
              abi: supportedWasmAbi,
              adult: false,
              origins: ['https://current$i.example.org'],
              coverOrigins: const [],
              wasmUrl: 'https://sources.example.org/current$i.wasm',
              sha256: '$i' * 64,
            ),
        ],
      );
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      final ids = registry.entries.map((row) => row.source.id).toSet();
      expect(registry.showAdult, isFalse);
      expect(ids, hasLength(4));
      expect(reviewed?.map((row) => row.entry.id), unorderedEquals(ids));

      void expectCatalog() {
        for (final entry in entries) {
          expect(
            find.text(entry.name),
            entry.adult ? findsNothing : findsOneWidget,
          );
        }
        expect(find.text(s.update), findsOneWidget);
        expect(find.text(s.install), findsNothing);
        expect(backend.fetches, hasLength(1));
        expect(backend.requests, isEmpty);
      }

      expectCatalog();
      await tapVisible(tester, find.byType(InputChip));
      await tapVisible(
        tester,
        find.widgetWithText(ChoiceChip, s.sourceHubNotInstalled),
      );
      await tapVisible(tester, find.widgetWithText(FilledButton, s.apply));
      expect(find.text(s.noMatchesFound), findsOneWidget);
      await tapVisible(tester, find.byTooltip(s.clearFilters));
      expectCatalog();

      final target = entries.last;
      final row = find.widgetWithText(ListTile, target.name);
      final remove = find.descendant(
        of: row,
        matching: find.byTooltip(s.sourceHubRemove),
      );
      await tapVisible(tester, remove);
      expect(find.text(s.sourceHubRemoveTitle(target.name)), findsOneWidget);
      await tapVisible(tester, find.widgetWithText(TextButton, s.cancel));
      expect(
        backend.installed.map((item) => item.source.id),
        unorderedEquals(ids),
      );
      await tapVisible(tester, remove);
      await tapVisible(tester, find.widgetWithText(FilledButton, s.remove));
      final remaining = ids.difference({target.id});
      for (final rows in [registry.entries, backend.installed]) {
        expect(rows.map((item) => item.source.id), unorderedEquals(remaining));
      }
      expect(
        find.descendant(of: row, matching: find.text(s.install)),
        findsOneWidget,
      );
      expect(backend.fetches, hasLength(1));
      expect(backend.requests, isEmpty);
      expect(backend.browsed, isEmpty);
    },
  );

  testWidgets(
    'Available keeps names during an outage but only publishes fresh reviews',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(640, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      WasmRepoEntry listing(String name, String digest) => WasmRepoEntry(
        id: 'example.new',
        name: name,
        language: 'en',
        version: 1,
        abi: supportedWasmAbi,
        adult: false,
        origins: const ['https://new.example.org'],
        coverOrigins: const [],
        iconUrl: 'https://sources.example.org/new.png',
        wasmUrl: 'https://sources.example.org/new.wasm',
        sha256: digest * 64,
      );

      final old = listing('Original listing', 'd');
      final catalogs = <List<WasmRepoEntry>?>[];
      final (backend, _, updates) = await _mountUpdates(
        tester,
        uninstalled: [old],
        onCatalogChanged: (rows) =>
            catalogs.add(rows?.map((row) => row.entry).toList()),
      );
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      final repo = backend.fetches.single;
      final warning = find.textContaining(s.sourceInstallWarning('Catalog'));
      final retry = find.descendant(
        of: find.widgetWithText(ListTile, old.name),
        matching: find.byTooltip(s.tryAgain),
      );
      final all = find.text(s.sourceInstallUpdateAll(2));
      expect(catalogs.last, [...updates, old]);
      expect(backend.icons, [(repo, old)]);
      expect(all, findsOneWidget);
      expect(find.text(s.install), findsOneWidget);
      catalogs.clear();

      Future<void> review(Finder trigger) async {
        final before = backend.fetches.length;
        await tapVisible(tester, trigger);
        final dialog = find.byType(AlertDialog);
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining(repo.origin),
          ),
          findsOneWidget,
        );
        expect(backend.fetches, hasLength(before));
        await tapVisible(
          tester,
          find.descendant(of: dialog, matching: find.text(s.refresh)),
        );
        expect(backend.fetches, List.filled(before + 1, repo));
      }

      backend.failRefresh = true;
      for (final trigger in [find.byTooltip(s.sourceInstallRefresh), retry]) {
        await review(trigger);
        expect(warning, findsOneWidget);
        expect(find.textContaining(s.downloadNetwork), findsOneWidget);
        expect(find.textContaining('private repository detail'), findsNothing);
        for (final entry in [...updates, old]) {
          final row = find.widgetWithText(ListTile, entry.name);
          expect(tester.widget<ListTile>(row).onTap, isNull);
        }
        expect(retry, findsOneWidget);
        expect(find.text(s.install), findsNothing);
        expect(find.text(s.update), findsNothing);
        expect(all, findsNothing);
        expect(backend.icons, [(repo, old)]);
        expect(backend.requests, isEmpty);
        expect(catalogs, isNotEmpty);
        expect(catalogs, everyElement(isNull));
      }

      final fresh = listing('Revised listing', 'e');
      backend
        ..failRefresh = false
        ..index = WasmRepoIndex(
          repoVersion: 1,
          name: 'Catalog',
          sources: [...updates, fresh],
        );
      await review(retry);
      expect(warning, findsNothing);
      expect(find.byTooltip(s.tryAgain), findsNothing);
      expect(find.text(old.name), findsNothing);
      expect(find.text(fresh.name), findsOneWidget);
      expect(catalogs.last, [...updates, fresh]);
      expect(catalogs.take(catalogs.length - 1), everyElement(isNull));
      expect(backend.icons, [(repo, old), (repo, fresh)]);
      final install = find.widgetWithText(FilledButton, s.install);
      final update = find.widgetWithText(FilledButton, s.update);
      expect(tester.widget<FilledButton>(install).onPressed, isNotNull);
      expect(update, findsNWidgets(2));
      for (final button in tester.widgetList<FilledButton>(update)) {
        expect(button.onPressed, isNotNull);
      }
      final batch = find.widgetWithText(
        TextButton,
        s.sourceInstallUpdateAll(2),
      );
      expect(tester.widget<TextButton>(batch).onPressed, isNotNull);
      expect(backend.requests, isEmpty);
    },
  );

  testWidgets('a narrow repository pane keeps Update below its package', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(384, 920);
    addTearDown(tester.view.reset);
    final (backend, _, entries) = await _mountUpdates(tester);
    final s = tester.element(find.byType(AvailableSourcesView)).l10n;
    final name = find.text(entries.first.name);
    final update = find.widgetWithText(FilledButton, s.update).first;
    await tester.ensureVisible(update);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(update).top,
      greaterThanOrEqualTo(tester.getRect(name).bottom),
    );
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(find.text(s.sourceRecoveryApprove), findsOneWidget);
    expect(backend.requests, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(backend.requests, isEmpty);
    expect(backend.fetches, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Browse uses the enabled post-install object after an explicit tap',
    (tester) async {
      final (backend, registry, updates) = await _mountUpdates(
        tester,
        offerBrowse: true,
      );
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      final entry = updates.first;
      expect(find.text(entry.name), findsOneWidget);
      await tester.tap(find.text(entry.name));
      await tester.pumpAndSettle();
      expect(backend.requests, isEmpty);
      await tester.tap(find.text(s.sourceRecoveryApprove));
      await tester.pumpAndSettle();
      final installed = registry.find(entry.id)!;
      expect(installed.source.sha256, entry.sha256);
      expect(backend.requests, [entry.id]);
      expect(backend.browsed, isEmpty);
      await tester.tap(find.text(s.browse));
      await tester.pumpAndSettle();
      expect(backend.browsed.single, same(installed.source));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(backend.fetches, hasLength(1));
    },
  );

  testWidgets(
    'disabling the reviewed package revokes the pending Browse action',
    (tester) async {
      final (backend, registry, updates) = await _mountUpdates(
        tester,
        offerBrowse: true,
      );
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      await tester.tap(find.text(updates.first.name));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.sourceRecoveryApprove));
      await tester.pumpAndSettle();
      expect(find.text(s.browse), findsOneWidget);
      await registry.enable(updates.first.id, false);
      await tester.pumpAndSettle();
      expect(find.text(s.browse), findsNothing);
      expect(find.text(s.sourceRecoveryUnavailable), findsOneWidget);
      expect(backend.browsed, isEmpty);
      expect(registry.find(updates.first.id)!.enabled, isFalse);
    },
  );

  testWidgets(
    'integrity failure needs a reviewed refresh and new package approval',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(640, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      WasmRepoEntry listing(int version) => WasmRepoEntry(
        id: 'example.new',
        name: 'New source',
        language: 'en',
        version: version,
        abi: supportedWasmAbi,
        adult: false,
        origins: ['https://v$version.example.org'],
        coverOrigins: ['https://covers$version.example.org'],
        wasmUrl: 'https://sources.example.org/new.wasm',
        sha256: (version == 2 ? 'd' : 'e') * 64,
      );

      final old = listing(2);
      final fresh = listing(3);
      List<AvailableSourceItem>? catalog;
      final (backend, registry, updates) = await _mountUpdates(
        tester,
        uninstalled: [old],
        onCatalogChanged: (rows) => catalog = rows,
      );
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      final repo = backend.fetches.single;
      final row = find.widgetWithText(ListTile, old.name);
      Finder inRow(String label) =>
          find.descendant(of: row, matching: find.text(label));
      final dialog = find.byType(AlertDialog);
      final confirm = find.descendant(
        of: dialog,
        matching: find.text(s.refresh),
      );
      expect(catalog!.last.entry, same(old));
      backend.installFailure = SourceIssue.releaseIntegrity;
      await tapVisible(tester, inRow(s.install));
      expect(find.textContaining(old.sha256), findsOneWidget);
      await tapVisible(tester, find.text(s.sourceRecoveryApprove));
      expect(inRow(s.repoReleaseIntegrity), findsOneWidget);
      expect(inRow(s.install), findsNothing);
      expect(catalog, isNull);
      expect(backend.requests, [old.id]);

      await tapVisible(tester, inRow(s.refresh));
      expect(find.textContaining(repo.origin), findsOneWidget);
      expect(find.text(s.sourceRecoveryApprove), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(backend.fetches, [repo]);
      expect(inRow(s.refresh), findsOneWidget);

      // Another successful operation cannot make the rejected receipt usable.
      backend.installFailure = null;
      await tapVisible(tester, find.text(updates.first.name));
      await tapVisible(tester, find.text(s.sourceRecoveryApprove));
      expect(inRow(s.refresh), findsOneWidget);
      expect(catalog, isNull);
      backend.failRefresh = true;
      await tapVisible(tester, find.text(old.name));
      await tapVisible(tester, confirm);
      expect(backend.fetches, [repo, repo]);
      expect(inRow(s.install), findsNothing);
      expect(tester.widget<ListTile>(row).onTap, isNull);
      expect(catalog, isNull);
      expect(registry.find(old.id), isNull);

      backend
        ..failRefresh = false
        ..index = WasmRepoIndex(
          repoVersion: 1,
          name: 'Catalog',
          sources: [...updates, fresh],
        );
      await tapVisible(
        tester,
        find.descendant(of: row, matching: find.byTooltip(s.tryAgain)),
      );
      await tapVisible(tester, confirm);
      expect(backend.fetches, [repo, repo, repo]);
      expect(catalog!.last.entry, same(fresh));
      expect(inRow(s.sourceInstallVersion(3)), findsOneWidget);
      await tapVisible(tester, inRow(s.install));
      expect(find.textContaining(old.sha256), findsNothing);
      for (final value in [
        fresh.sha256,
        ...fresh.origins,
        ...fresh.coverOrigins,
      ]) {
        expect(find.textContaining(value), findsOneWidget);
      }
      expect(backend.requests, [old.id, updates.first.id]);
      await tapVisible(tester, find.text(s.sourceRecoveryApprove));
      expect(backend.requests, [old.id, updates.first.id, fresh.id]);
      final installed = registry.find(fresh.id)!.source;
      expect(installed.version, fresh.version);
      expect(installed.sha256, fresh.sha256);
      expect(installed.origins, fresh.origins);
      expect(installed.coverOrigins, fresh.coverOrigins);
    },
  );

  testWidgets('a failed batch cannot submit rejected packages again', (
    tester,
  ) async {
    final (backend, registry, updates) = await _mountUpdates(tester);
    final s = tester.element(find.byType(AvailableSourcesView)).l10n;
    backend.installFailure = SourceIssue.releaseIntegrity;
    await tapVisible(tester, find.text(s.sourceInstallUpdateAll(2)));
    await tapVisible(tester, find.text(s.sourceInstallApproveUpdates));
    expect(backend.requests, updates.map((entry) => entry.id));
    expect(find.text(s.sourceInstallUpdateAll(2)), findsNothing);
    expect(find.text(s.update), findsNothing);
    for (final entry in updates) {
      final row = find.widgetWithText(ListTile, entry.name);
      expect(
        find.descendant(of: row, matching: find.text(s.refresh)),
        findsOneWidget,
      );
      expect(registry.find(entry.id)!.source.version, 1);
    }
    expect(backend.fetches, hasLength(1));
  });

  testWidgets('retrying a failed update asks for the exact grants again', (
    tester,
  ) async {
    final (backend, registry, updates) = await _mountUpdates(tester);
    final s = tester.element(find.byType(AvailableSourcesView)).l10n;
    final entry = updates.first;
    backend.installFailure = SourceIssue.network;
    await tester.tap(find.text(entry.name));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.sourceRecoveryApprove));
    await tester.pumpAndSettle();
    expect(find.text(s.downloadNetwork), findsOneWidget);
    expect(backend.requests, [entry.id]);
    backend.installFailure = null;
    await tester.tap(find.text(s.tryAgain));
    await tester.pumpAndSettle();
    expect(find.textContaining(entry.sha256), findsOneWidget);
    expect(backend.requests, [entry.id]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(registry.find(entry.id)!.source.version, 1);
    await tester.tap(find.text(s.tryAgain));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.sourceRecoveryApprove));
    await tester.pumpAndSettle();
    expect(backend.requests, [entry.id, entry.id]);
    expect(registry.find(entry.id)!.source.version, entry.version);
  });

  testWidgets(
    'filtered bulk review includes only eligible matches and keeps the grants',
    (tester) async {
      final extra = WasmRepoEntry(
        id: 'example.movie',
        name: 'Movie package',
        language: 'en',
        version: 2,
        abi: supportedWasmAbi,
        adult: false,
        supportedTypes: const ['movie', 'series'],
        origins: const ['https://films.example.org'],
        coverOrigins: const [],
        wasmUrl: 'https://sources.example.org/film.wasm',
        sha256: 'd' * 64,
      );
      final (backend, registry, updates) = await _mountUpdates(
        tester,
        additional: [extra],
      );
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      expect(find.text(s.sourceInstallUpdateAll(3)), findsOneWidget);
      await tap(find.byType(InputChip));
      await tap(find.widgetWithText(ChoiceChip, s.providerManhwa));
      await tap(find.widgetWithText(ChoiceChip, s.sourceInstallUpdates));
      await tap(find.widgetWithText(FilledButton, s.apply));
      expect(find.text(extra.name), findsNothing);
      expect(find.text(updates.first.name), findsOneWidget);
      expect(backend.fetches, hasLength(1));
      expect(backend.requests, isEmpty);
      await tap(find.text(s.sourceInstallUpdateAll(2)));
      final review = find.byType(AlertDialog);
      for (final entry in updates.take(2)) {
        expect(
          find.descendant(of: review, matching: find.textContaining(entry.id)),
          findsOneWidget,
        );
      }
      expect(find.textContaining(extra.id), findsNothing);
      expect(find.textContaining(extra.origins.single), findsNothing);
      await tap(find.text(s.sourceInstallApproveUpdates));
      expect(backend.requests, [updates[0].id, updates[1].id]);
      expect(registry.find(extra.id)?.source.version, 1);
      expect(find.text(s.noMatchesFound), findsOneWidget);
      expect(backend.fetches, hasLength(1));
    },
  );

  testWidgets(
    'availability follows current repository ownership without another refresh',
    (tester) async {
      final (backend, registry, updates) = await _mountUpdates(tester);
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      final other = backend.installed.last;
      backend.installed
        ..clear()
        ..add(
          InstalledSource(
            other.source,
            Uri.https('other.example.org', '/index.json'),
            true,
          ),
        );
      await registry.reload();
      await tester.pumpAndSettle();
      Future<void> filter(String status) async {
        await tester.tap(find.byType(InputChip));
        await tester.pumpAndSettle();
        final chip = find.widgetWithText(ChoiceChip, status);
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
        final apply = find.widgetWithText(FilledButton, s.apply);
        await tester.ensureVisible(apply);
        await tester.tap(apply);
        await tester.pumpAndSettle();
      }

      await filter(s.sourceHubNotInstalled);
      expect(find.text(updates.first.name), findsOneWidget);
      expect(find.text(other.source.name), findsNothing);
      await filter(s.installed);
      expect(find.text(s.noMatchesFound), findsOneWidget);
      expect(find.text(s.install), findsNothing);
      expect(backend.fetches, hasLength(1));
      expect(backend.requests, isEmpty);
    },
  );

  testWidgets(
    'bulk approval shows each package and rechecks the adult lock before installing',
    (tester) async {
      final (backend, registry, updates) = await _mountUpdates(tester);
      await tester.tap(find.text('Update all (2)'));
      await tester.pumpAndSettle();
      for (final entry in updates) {
        for (final value in [
          entry.id,
          ...entry.origins,
          ...entry.coverOrigins,
          entry.sha256,
        ]) {
          expect(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.textContaining(value),
            ),
            findsOneWidget,
          );
        }
      }
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Approve & update all'));
      await tester.pumpAndSettle();
      expect(backend.requests, [updates.first.id]);
      expect(find.text('Restricted source'), findsNothing);
      expect(registry.find(updates.first.id)?.source.version, 2);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('restoring adult access cannot revive a stale batch approval', (
    tester,
  ) async {
    final (backend, registry, _) = await _mountUpdates(tester);
    await tester.tap(find.text('Update all (2)'));
    await tester.pumpAndSettle();
    registry.restrictAdult(true);
    registry.restrictAdult(false);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve & update all'));
    await tester.pumpAndSettle();
    expect(backend.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'leaving during a batch publishes the first completed install and stops the rest',
    (tester) async {
      final (backend, registry, updates) = await _mountUpdates(tester);
      final gate = Completer<void>();
      backend.pendingInstall = gate.future;
      await tester.tap(find.text('Update all (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Approve & update all'));
      await tester.pump();
      expect(backend.requests, [updates.first.id]);
      await tester.pump(const Duration(milliseconds: 300));
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      expect(find.text(s.sourceManagerUpdatingStep(1, 2)), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      gate.complete();
      await tester.pumpAndSettle();
      expect(backend.requests, [updates.first.id]);
      expect(registry.find(updates.first.id)?.source.version, 2);
      expect(registry.find(updates.last.id)?.source.version, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed source reload clears the busy state and protects private errors',
    (tester) async {
      final (backend, registry, updates) = await _mountUpdates(tester);
      await tester.tap(find.text('Update all (2)'));
      await tester.pumpAndSettle();
      backend.failLoad = true;
      await tester.tap(find.text('Approve & update all'));
      await tester.pumpAndSettle();
      expect(backend.requests, updates.map((entry) => entry.id));
      expect(
        find.textContaining('Could not reload installed sources'),
        findsOneWidget,
      );
      expect(find.textContaining('private-path'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      backend.failLoad = false;
      await tester.tap(find.text(s.tryAgain));
      await tester.pumpAndSettle();
      expect(backend.requests, updates.map((entry) => entry.id));
      expect(backend.fetches, hasLength(1));
      for (final entry in updates) {
        expect(registry.find(entry.id)?.source.version, entry.version);
      }
      expect(find.text(s.sourceInstallReloadFailed), findsNothing);
    },
  );

  test(
    'SourcePinsStore persists pinned sources and last-used source',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SourcePinsStore(prefs);

      expect(await store.loadPinned(), isEmpty);
      expect(await store.loadLastUsed(), isNull);

      await store.togglePin('org.example.alpha');
      await store.recordLastUsed('org.example.alpha');

      // Re-instantiate store against the same SharedPreferences (simulates restart).
      final reopened = SourcePinsStore(prefs);
      expect(await reopened.loadPinned(), {'org.example.alpha'});
      expect(await reopened.loadLastUsed(), 'org.example.alpha');

      await reopened.togglePin('org.example.alpha');
      expect(await reopened.loadPinned(), isEmpty);
    },
  );

  testWidgets(
    'AvailableSourcesView lists repo sources, flags updates, and installs after approval',
    (tester) async {
      final repoUri = Uri.parse('https://example.org/repo/index.json');
      final backend = _FakeBackend()
        ..installed.add(
          InstalledSource(
            Source(
              id: 'org.example.updated',
              name: 'Chronicle Hub',
              base: Uri.parse('https://chronicle.example.org'),
              language: 'en',
              version: 1,
              sha256: '1' * 64,
              origins: const ['https://chronicle.example.org'],
            ),
            repoUri,
            true,
          ),
        )
        ..index = const WasmRepoIndex(
          repoVersion: 1,
          name: 'Community Sources',
          sources: [
            WasmRepoEntry(
              id: 'org.example.updated',
              name: 'Chronicle Hub',
              language: 'en',
              version: 2,
              abi: 1,
              adult: false,
              wasmUrl: 'https://example.org/repo/chronicle.wasm',
              sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              origins: ['https://chronicle.example.org'],
              coverOrigins: [],
              description: 'Updated source',
            ),
            WasmRepoEntry(
              id: 'org.example.fresh',
              name: 'Persian Tales',
              iconUrl: 'https://example.org/repo/persian.png',
              language: 'fa',
              version: 1,
              abi: 1,
              adult: false,
              wasmUrl: 'https://example.org/repo/persian.wasm',
              sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
              origins: ['https://tales.example.org'],
              coverOrigins: [],
              description: 'New source',
            ),
          ],
        );

      final registry = SourceRegistry(backend);
      final directory = RepositoryDirectory(
        _MemoryRepoStore([
          RepositoryPin(name: 'Community Sources', url: repoUri.toString()),
        ]),
        fetchIndex: backend.fetchRepositoryIndex,
      );

      List<AvailableSourceItem>? reviewed;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: AvailableSourcesView(
              directory: directory,
              registry: registry,
              backend: backend,
              onCatalogChanged: (items) => reviewed = items,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(reviewed, isNull);
      await _approveRefresh(tester, backend, repoUri);
      expect(reviewed, hasLength(2));
      expect(find.text('Updates available'), findsOneWidget);
      expect(find.text('Update'), findsWidgets);
      expect(find.text('Persian Tales'), findsOneWidget);
      await tester.ensureVisible(find.text('Persian Tales'));
      await tester.pumpAndSettle();
      expect(backend.icons, [(repoUri, backend.index!.sources.last)]);
      expect(find.text('Install'), findsOneWidget);

      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(find.text('Install Persian Tales?'), findsOneWidget);
      await tester.tap(find.text('Approve & install'));
      await tester.pumpAndSettle();

      expect(
        backend.installed.any((e) => e.source.id == 'org.example.fresh'),
        isTrue,
      );
      expect(find.text('Installed'), findsOneWidget);

      // Reopening Available in the same session uses the reviewed listing.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: AvailableSourcesView(
              directory: directory,
              registry: registry,
              backend: backend,
              initialCatalog: reviewed,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(backend.fetches, [repoUri]);
      expect(find.text('Persian Tales'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);
    },
  );

  testWidgets('AppearanceChoices supports Warm Gold and all IReader themes', (
    tester,
  ) async {
    Palette selected = Palette.system;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        theme: ReaderDesign.theme(Palette.gold, Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: AppearanceChoices(
              value: selected,
              onChanged: (next) async => selected = next,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final strips = find.byType(ListView);
    for (final (palette, label) in const [
      (Palette.gold, 'Warm Gold'),
      (Palette.sepia, 'Sepia'),
      (Palette.midnight, 'Midnight Dusk'),
    ]) {
      final chip = find.byKey(ValueKey(palette));
      await tester.dragUntilVisible(chip, strips.first, const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: chip, matching: find.text(label)),
        findsOneWidget,
      );
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(selected, palette);
    }
    // The full reference catalog lives in a separate, lazily built strip.
    expect(Palette.reference, hasLength(40));
    final last = find.byKey(ValueKey(Palette.reference.last));
    await tester.dragUntilVisible(last, strips.last, const Offset(-480, 0));
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(selected, Palette.reference.last);
  });
}
