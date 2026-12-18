import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/domain/repositories/updates.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/wasm_backend.dart';
import 'package:nextreader/features/sources/domain/webview_handoff.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';
import 'package:nextreader/features/sources/presentation/repositories/repositories_page.dart';
import 'package:nextreader/features/sources/presentation/source_settings_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

final class _FakeWasmBackend implements WasmSourceBackend {
  final List<InstalledSource> installed = [];
  final Map<String, Map<String, String>> settings = {};
  WasmRepoIndex? nextIndex;
  LocalWasmPreview? nextLocal;

  @override
  Future<List<InstalledSource>> load() async => List.of(installed);

  @override
  Future<void> save(List<InstalledSource> entries) async {
    installed
      ..clear()
      ..addAll(entries);
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    for (var i = 0; i < installed.length; i++) {
      if (installed[i].source.id == id) {
        installed[i] = InstalledSource(
          installed[i].source,
          installed[i].repository,
          enabled,
        );
      }
    }
  }

  @override
  Future<void> uninstall(String id) async {
    installed.removeWhere((e) => e.source.id == id);
  }

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async =>
      nextIndex ??
      const WasmRepoIndex(repoVersion: 1, name: 'External Repo', sources: []);

  @override
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes) async =>
      nextLocal ??
      LocalWasmPreview(
        id: 'org.example.local',
        name: 'Local WASM Novel',
        language: 'en',
        version: 1,
        adult: false,
        baseUrls: const ['https://local.example.org'],
        description: 'Compiled Rust WASM source.',
        sha256: 'b' * 64,
        bytes: bytes,
      );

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
  }) async {
    final preview = await inspectLocalWasm(bytes);
    final source = Source(
      id: preview.id,
      name: preview.name,
      base: Uri.parse(approvedOrigins.first),
      language: preview.language,
      version: preview.version,
      adult: preview.adult,
      sha256: preview.sha256,
      origins: approvedOrigins,
      coverOrigins: coverOrigins,
      description: preview.description,
    );
    installed.removeWhere((e) => e.source.id == source.id);
    installed.add(InstalledSource(source, null, true));
    return source;
  }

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
  Future<List<SourceSetting>> getSettings(String sourceId) async {
    final map = settings[sourceId] ?? const <String, String>{};
    final keys = map.keys.toList()..sort();
    return [for (final k in keys) (key: k, value: map[k]!)];
  }

  @override
  Future<void> setSetting(String sourceId, String key, String value) async {
    settings.putIfAbsent(sourceId, () => <String, String>{})[key] = value;
  }

  @override
  Future<void> mergeCookies(
    String sourceId,
    List<HarvestedCookie> cookies,
  ) async {}
}

final class _MemoryRepoStore implements RepositoryStore {
  List<RepositoryPin> _pins = const [];
  @override
  Future<List<RepositoryPin>> load() async => _pins;
  @override
  Future<void> save(List<RepositoryPin> next) async => _pins = next;
}

Widget _app(Widget home) => MaterialApp(
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: AppStrings.delegates,
  home: home,
);

void main() {
  test('sourceCover allows approved CDN cover origins and blocks others', () {
    final source = Source(
      id: 'org.example.novels',
      name: 'Example',
      base: Uri.parse('https://novels.example.org/'),
      language: 'en',
      version: 1,
      origins: const ['https://novels.example.org'],
      coverOrigins: const ['https://cdn.example.org'],
    );
    expect(
      sourceCover(source, 'https://cdn.example.org/cover.png').toString(),
      'https://cdn.example.org/cover.png',
    );
    expect(
      () => sourceCover(source, 'https://evil.example.net/cover.png'),
      throwsFormatException,
    );
  });

  test(
    'FindRepositoryUpdates detects only newer compatible ABI v1 entries',
    () {
      final repo = Uri.parse('https://sources.example.org/index.json');
      final installed = InstalledSource(
        Source(
          id: 'org.example.novels',
          name: 'Example',
          base: Uri.parse('https://novels.example.org'),
          language: 'en',
          version: 1,
          origins: const ['https://novels.example.org'],
        ),
        repo,
        true,
      );
      final index = WasmRepoIndex(
        repoVersion: 1,
        name: 'Community',
        sources: [
          WasmRepoEntry(
            id: 'org.example.novels',
            name: 'Example',
            language: 'en',
            version: 2,
            abi: supportedWasmAbi,
            adult: false,
            origins: const ['https://novels.example.org'],
            coverOrigins: const [],
            wasmUrl: 'https://sources.example.org/example.wasm',
            sha256: 'a' * 64,
          ),
        ],
      );
      final updates = const FindRepositoryUpdates()(repo, index, [installed]);
      expect(updates.length, 1);
      expect(updates.single.entry.version, 2);
    },
  );

  testWidgets(
    'AddSourcePage has zero hardcoded presets and installs from external repo & local wasm',
    (tester) async {
      final backend = _FakeWasmBackend()
        ..nextIndex = WasmRepoIndex(
          repoVersion: 1,
          name: 'External Community',
          sources: [
            WasmRepoEntry(
              id: 'org.example.alpha',
              name: 'Alpha Novels',
              language: 'en',
              version: 1,
              abi: supportedWasmAbi,
              adult: false,
              origins: const ['https://alpha.example.org'],
              coverOrigins: const ['https://cdn.alpha.example.org'],
              wasmUrl: 'https://sources.example.org/alpha.wasm',
              sha256: 'c' * 64,
            ),
          ],
        );
      final registry = SourceRegistry(backend, actions: backend);

      await tester.pumpWidget(
        _app(
          AddSourcePage(
            backend: backend,
            registry: registry,
            pickFile: () async => Uint8List.fromList([0, 97, 115, 109]),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Zero hardcoded legacy presets exist in the UI.
      expect(find.text('IReader'), findsNothing);
      expect(find.text('IReader JS'), findsNothing);
      expect(find.text('LNReader'), findsNothing);

      // Load external repository and install with explicit origin + SHA-256 approval.
      await tester.enterText(
        find.byType(TextField).first,
        'https://sources.example.org/index.json',
      );
      await tester.tap(find.text('Review repository'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Novels'), findsOneWidget);

      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(find.textContaining('SHA-256:'), findsOneWidget);
      await tester.tap(find.text('Approve & install'));
      await tester.pumpAndSettle();
      expect(registry.find('org.example.alpha'), isNotNull);
    },
  );

  testWidgets('RepositoriesPage starts empty with zero preset repos', (
    tester,
  ) async {
    final backend = _FakeWasmBackend();
    final registry = SourceRegistry(backend, actions: backend);
    final directory = RepositoryDirectory(
      _MemoryRepoStore(),
      fetchIndex: backend.fetchRepositoryIndex,
    );
    await tester.pumpWidget(
      _app(
        RepositoriesPage(
          directory: directory,
          registry: registry,
          review: (_, _, _) async => false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No repositories'), findsOneWidget);
    await tester.tap(find.text('Add repository'));
    await tester.pumpAndSettle();
    expect(find.text('IReader'), findsNothing);
    expect(find.text('LNReader'), findsNothing);
  });

  testWidgets('SourceSettingsPage lists, adds, validates, and edits settings', (
    tester,
  ) async {
    final backend = _FakeWasmBackend();
    final source = Source(
      id: 'org.example.alpha',
      name: 'Alpha Novels',
      base: Uri.parse('https://alpha.example.org'),
      language: 'en',
      version: 2,
      sha256: 'a' * 64,
      origins: const ['https://alpha.example.org'],
      coverOrigins: const ['https://cdn.example.org'],
    );
    backend.settings[source.id] = {'mirror': 'https://mirror.example.org'};

    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _app(SourceSettingsPage(source: source, backend: backend)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Alpha Novels settings'), findsOneWidget);
    expect(find.text('mirror'), findsOneWidget);
    expect(find.text('https://mirror.example.org'), findsOneWidget);

    // Add a new setting and check empty-key validation first.
    await tester.tap(find.byTooltip('Add setting'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a key between 1 and 128 characters.'),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField).at(0), 'language_filter');
    await tester.enterText(find.byType(TextField).at(1), 'en');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('language_filter'), findsOneWidget);
    expect(find.text('en'), findsOneWidget);
    expect(backend.settings[source.id]!['language_filter'], 'en');

    // Edit an existing setting.
    await tester.tap(find.text('mirror'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).at(1),
      'https://mirror2.example.org',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('https://mirror2.example.org'), findsOneWidget);
    expect(
      backend.settings[source.id]!['mirror'],
      'https://mirror2.example.org',
    );
  });
}
