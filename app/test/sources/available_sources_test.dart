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

final class _FakeBackend implements WasmSourceBackend {
  final List<InstalledSource> installed = [];
  WasmRepoIndex? index;

  @override
  Future<List<InstalledSource>> load() async => List.of(installed);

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
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async =>
      index ??
      const WasmRepoIndex(repoVersion: 1, name: 'Test Repo', sources: []);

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
  Future<BookDetails> details(Source source, RemoteBook book) async =>
      (book: book, summary: '', chapters: const <RemoteChapter>[]);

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

void main() {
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

      expect(reportedCount, 2);
      expect(find.text('Updates available'), findsOneWidget);
      expect(find.text('Update'), findsWidgets);
      expect(find.text('Persian Tales'), findsOneWidget);
      expect(find.text('Install'), findsOneWidget);

      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(find.text('Install Persian Tales?'), findsOneWidget);
      await tester.tap(find.text('Approve & Install'));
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

    expect(find.text('Warm Gold'), findsOneWidget);
    expect(find.text('Midnight Dusk'), findsOneWidget);
    expect(find.text('Sepia'), findsOneWidget);
    await tester.tap(find.text('Warm Gold'));
    await tester.pumpAndSettle();
    expect(selected, Palette.gold);
  });
}
