import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/extractor_auto_sync.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/repositories/directory.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/available_sources_view.dart';
import 'package:omnira/features/sources/presentation/sources_page.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../downloads/source_library_test.dart' show Store;

class _PinStore implements RepositoryStore {
  _PinStore(this._pins);
  List<RepositoryPin> _pins;

  @override
  Future<List<RepositoryPin>> load() async => _pins;

  @override
  Future<void> save(List<RepositoryPin> next) async => _pins = next;
}

class _ProviderRepoBackend extends Store implements WasmSourceBackend {
  final _stored = <InstalledSource>[];
  final installedIds = <String>[];
  final cachedFetches = <Uri>[];
  final networkFetches = <Uri>[];
  late WasmRepoIndex repoIndex;

  @override
  Future<List<InstalledSource>> load() async => List.of(_stored);

  @override
  Future<void> save(List<InstalledSource> entries) async {
    _stored
      ..clear()
      ..addAll(entries);
  }

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async {
    networkFetches.add(url);
    return repoIndex;
  }

  Future<WasmRepoIndex> fetchRepositoryIndexCached(Uri url) async {
    cachedFetches.add(url);
    return repoIndex;
  }

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async {
    installedIds.add(entry.id);
    final source = Source(
      id: entry.id,
      name: entry.name,
      base: Uri.parse(entry.origins.first),
      language: entry.language,
      version: entry.version,
      sha256: entry.sha256,
      origins: approvedOrigins,
      coverOrigins: coverOrigins,
      extractorOnly: entry.extractorOnly,
      supportedTypes: entry.supportedTypes,
    );
    _stored.removeWhere((item) => item.source.id == source.id);
    _stored.add(InstalledSource(source, repository, true));
    return source;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

WasmRepoEntry _entry(
  String id,
  String name, {
  required Uri repo,
  List<String> types = const ['movie', 'series'],
  bool extractorOnly = false,
  List<String> dependencies = const [],
  String? sha,
}) => WasmRepoEntry(
  id: id,
  name: name,
  language: 'en',
  version: 1,
  abi: supportedWasmAbi,
  adult: false,
  origins: ['https://$id.example.org'],
  coverOrigins: const [],
  wasmUrl: '',
  sha256: sha ?? 'a' * 64,
  supportedTypes: types,
  extractorOnly: extractorOnly,
  release: (
    repository: repo,
    receipt: 'receipt-$id',
    signed: true,
    channel: 'stable',
    size: 128,
    maintenance: 'active',
    changelog: '',
    replacements: const [],
    dependencies: dependencies,
    screenshots: const [],
    previous: false,
    held: false,
    compatible: true,
  ),
);

void main() {
  testWidgets(
    'AvailableSourcesView loads from cache by default, hides provider-only entries, and installs all providers with a movie source',
    (tester) async {
      final repoUrl = Uri.parse('https://movies.example.org/index.json');
      final backend = _ProviderRepoBackend();
      final movieSource = _entry(
        'movie.flix',
        'FlixHub',
        repo: repoUrl,
        types: const ['movie', 'series'],
        dependencies: const ['provider.vidsrc'],
      );
      final declaredProvider = _entry(
        'provider.vidsrc',
        'VidSrc Provider',
        repo: repoUrl,
        types: const [],
        extractorOnly: true,
        sha: 'b' * 64,
      );
      final companionProvider = _entry(
        'provider.megacloud',
        'MegaCloud Provider',
        repo: repoUrl,
        types: const [],
        extractorOnly: true,
        sha: 'c' * 64,
      );
      backend.repoIndex = WasmRepoIndex(
        repoVersion: 1,
        name: 'Movie Repo',
        sources: [movieSource, declaredProvider, companionProvider],
      );

      final pin = RepositoryPin(
        name: 'Movie Repo',
        url: repoUrl.toString(),
        checkedAt: DateTime.utc(2026),
        count: 3,
      );
      final directory = RepositoryDirectory(
        _PinStore([pin]),
        fetchIndex: backend.fetchRepositoryIndex,
        fetchCachedIndex: backend.fetchRepositoryIndexCached,
      );
      final registry = SourceRegistry(backend);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: AvailableSourcesView(
              directory: directory,
              registry: registry,
              backend: backend,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Opening Available uses the local disk cache and makes ZERO GitHub network calls!
      expect(backend.cachedFetches, [repoUrl]);
      expect(backend.networkFetches, isEmpty);

      // Only the browseable movie source appears; provider-only entries are hidden.
      expect(find.text('FlixHub'), findsOneWidget);
      expect(find.text('VidSrc Provider'), findsNothing);
      expect(find.text('MegaCloud Provider'), findsNothing);

      // Installing FlixHub installs declared + companion providers automatically!
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      await tester.tap(find.widgetWithText(FilledButton, s.install));
      await tester.pumpAndSettle();

      expect(
        backend.installedIds,
        ['provider.vidsrc', 'movie.flix', 'provider.megacloud'],
      );

      // Explicit Refresh hits the network fetch path.
      await tester.tap(find.text(s.sourceInstallRefresh));
      await tester.pumpAndSettle();
      expect(backend.networkFetches, [repoUrl]);

      // Installed SourcesPage hides provider-only modules in BOTH browse and manage modes.
      for (final discover in [true, false]) {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: SourcesPage(
                discover: discover,
                registry: registry,
                onSave: (_, _, _, {existing}) async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('FlixHub'), findsOneWidget);
        expect(find.text('VidSrc Provider'), findsNothing);
        expect(find.text('MegaCloud Provider'), findsNothing);
      }
    },
  );

  testWidgets(
    'Refreshing a repository automatically installs all extractor-only providers in the background',
    (tester) async {
      final repoUrl = Uri.parse('https://extractors.example.org/index.json');
      final backend = _ProviderRepoBackend();
      final movieSource = _entry(
        'movie.cine',
        'CineStream',
        repo: repoUrl,
        types: const ['movie', 'series'],
      );
      final extractorA = _entry(
        'provider.bollyflix',
        'Bollyflix Extractor',
        repo: repoUrl,
        types: const [],
        extractorOnly: true,
        sha: 'd' * 64,
      );
      final extractorB = _entry(
        'provider.4khdhub',
        '4KHDHub Extractor',
        repo: repoUrl,
        types: const [],
        extractorOnly: true,
        sha: 'e' * 64,
      );
      backend.repoIndex = WasmRepoIndex(
        repoVersion: 1,
        name: 'Cinema Repo',
        sources: [movieSource, extractorA, extractorB],
      );

      final pin = RepositoryPin(
        name: 'Cinema Repo',
        url: repoUrl.toString(),
        checkedAt: DateTime.utc(2026),
        count: 3,
      );
      final directory = RepositoryDirectory(
        _PinStore([pin]),
        fetchIndex: backend.fetchRepositoryIndex,
        fetchCachedIndex: backend.fetchRepositoryIndexCached,
      );
      final registry = SourceRegistry(backend);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: AvailableSourcesView(
              directory: directory,
              registry: registry,
              backend: backend,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cached open did not install anything yet.
      expect(backend.installedIds, isEmpty);

      // Refreshing the repository auto-installs ALL extractor-only providers
      // even before the user installs CineStream!
      final s = tester.element(find.byType(AvailableSourcesView)).l10n;
      await tester.tap(find.text(s.sourceInstallRefresh));
      await tester.pumpAndSettle();

      expect(
        backend.installedIds,
        containsAll(['provider.bollyflix', 'provider.4khdhub']),
      );
      expect(backend.installedIds, isNot(contains('movie.cine')));
    },
  );

  test(
    'ExtractorAutoSync throttles periodic sync to 6h and self-heals a video source on 0 streams',
    () async {
      ExtractorAutoSync.resetForTesting();
      final repoUrl = Uri.parse('https://heal.example.org/index.json');
      final backend = _ProviderRepoBackend();
      final movieSource = _entry(
        'movie.cine',
        'CineStream',
        repo: repoUrl,
        types: const ['movie'],
      );
      final extractor = _entry(
        'provider.gdflix',
        'GDFlix',
        repo: repoUrl,
        types: const [],
        extractorOnly: true,
        sha: 'f' * 64,
      );
      backend.repoIndex = WasmRepoIndex(
        repoVersion: 1,
        name: 'Heal Repo',
        sources: [movieSource, extractor],
      );
      final pin = RepositoryPin(
        name: 'Heal Repo',
        url: repoUrl.toString(),
        checkedAt: DateTime.utc(2026),
        count: 2,
      );
      final directory = RepositoryDirectory(
        _PinStore([pin]),
        fetchIndex: backend.fetchRepositoryIndex,
        fetchCachedIndex: backend.fetchRepositoryIndexCached,
      );
      final registry = SourceRegistry(backend);
      // Install only CineStream initially (simulating an outdated repo state).
      await backend.installFromRepo(
        movieSource,
        approvedOrigins: movieSource.origins,
        coverOrigins: const [],
        repository: repoUrl,
      );
      await registry.load();
      backend.installedIds.clear();

      // Within the 6-hour window: syncAll skips without touching the network.
      final skipped = await ExtractorAutoSync.syncAll(
        directory: directory,
        registry: registry,
        backend: backend,
        lastSyncedAt: DateTime.now().subtract(const Duration(hours: 1)),
      );
      expect(skipped, 0);
      expect(backend.networkFetches, isEmpty);

      // Self-heal for CineStream refreshes its repo and installs the missing extractor!
      final healed = await ExtractorAutoSync.refreshForSource(
        sourceId: 'movie.cine',
        directory: directory,
        registry: registry,
        backend: backend,
      );
      expect(healed, 1);
      expect(backend.installedIds, ['provider.gdflix']);
    },
  );
}
