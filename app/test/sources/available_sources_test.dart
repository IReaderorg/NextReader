import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/preferences/presentation/reader_controls.dart';
import 'package:nextreader/features/sources/data/source_pins_store.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/wasm_backend.dart';
import 'package:nextreader/features/sources/domain/webview_handoff.dart';
import 'package:nextreader/features/sources/presentation/available_sources_view.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  Future<void>? pendingInstall;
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
  ) async => const [];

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

Future<void> _approveRefresh(
  WidgetTester tester,
  _FakeBackend backend,
  Uri repository,
) async {
  final labels = tester.element(find.byType(AvailableSourcesView)).l10n;
  expect(backend.fetches, isEmpty);
  await tester.tap(find.byTooltip(labels.sourceInstallRefresh));
  await tester.pumpAndSettle();
  final dialog = find.byType(AlertDialog);
  expect(
    find.descendant(
      of: dialog,
      matching: find.textContaining(repository.origin),
    ),
    findsOneWidget,
  );
  expect(backend.fetches, isEmpty);
  expect(backend.icons, isEmpty);
  expect(backend.requests, isEmpty);
  await tester.tap(
    find.descendant(of: dialog, matching: find.text(labels.refresh)),
  );
  await tester.pumpAndSettle();
  expect(backend.fetches, [repository]);
}

Future<(_FakeBackend, SourceRegistry, List<WasmRepoEntry>)> _mountUpdates(
  WidgetTester tester,
) async {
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
  ];
  backend.index = WasmRepoIndex(
    repoVersion: 1,
    name: 'Catalog',
    sources: updates,
  );
  for (final entry in updates) {
    backend.installed.add(
      InstalledSource(
        Source(
          id: entry.id,
          name: entry.name,
          language: entry.language,
          version: 1,
          base: Uri.parse(entry.origins.first),
          adult: entry.adult,
          sha256: 'c' * 64,
        ),
        repo,
        true,
      ),
    );
  }
  await registry.setShowAdult(true);
  final directory = RepositoryDirectory(
    _MemoryRepoStore([RepositoryPin(name: 'Catalog', url: repo.toString())]),
    fetchIndex: backend.fetchRepositoryIndex,
  );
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
  await _approveRefresh(tester, backend, repo);
  return (backend, registry, updates);
}

void main() {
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

  testWidgets(
    'restoring adult access cannot revive a stale batch approval',
    (tester) async {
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
    },
  );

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
      final (backend, _, updates) = await _mountUpdates(tester);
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

      int? reportedCount;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: AvailableSourcesView(
              directory: directory,
              registry: registry,
              backend: backend,
              onCountChanged: (n) => reportedCount = n,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(reportedCount, 0);
      await _approveRefresh(tester, backend, repoUri);
      expect(reportedCount, 2);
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
