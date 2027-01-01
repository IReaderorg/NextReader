import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/repositories/directory.dart';
import 'package:omnira/features/sources/domain/repositories/updates.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/domain/webview_handoff.dart';
import 'package:omnira/features/sources/presentation/add_source_page.dart';
import 'package:omnira/features/sources/presentation/repositories/repositories_page.dart';
import 'package:omnira/features/sources/presentation/source_install_controls.dart';
import 'package:omnira/features/sources/presentation/source_settings_page.dart';
import 'package:omnira/l10n/app_strings.dart';

final class _FakeWasmBackend implements WasmSourceBackend, SourceArtwork {
  final icons = <(Uri, WasmRepoEntry)>[];
  @override
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry) async {
    icons.add((repository, entry));
    return null;
  }

  @override
  Future<Uint8List?> sourceIcon(Source source) async => null;

  final List<InstalledSource> installed = [];
  final Map<String, Map<String, String>> settings = {};
  SourceFailure? installFailure;
  SourceFailure? settingsFailure;
  bool failLoad = false;
  int localWrites = 0;
  WasmRepoIndex? nextIndex;
  LocalWasmPreview? nextLocal;

  @override
  Future<List<InstalledSource>> load() async {
    if (failLoad) throw const SourceFailure(SourceIssue.unavailable);
    return List.of(installed);
  }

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
    if (installFailure case final issue?) throw issue;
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
    localWrites++;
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
  Future<List<SourceSetting>> getSettings(String sourceId) async {
    if (settingsFailure case final issue?) throw issue;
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
  testWidgets(
    'local install reviews the file once and retries only a failed read',
    (tester) async {
      final backend = _FakeWasmBackend();
      final registry = SourceRegistry(backend, actions: backend);
      var picks = 0;
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => AddSourcePage(
                      backend: backend,
                      registry: registry,
                      chooseLocal: true,
                      pickFile: () async {
                        picks++;
                        return Uint8List.fromList([0, 97, 115, 109]);
                      },
                    ),
                  ),
                ),
                child: Text(context.l10n.sourceInstallLocal),
              ),
            ),
          ),
        ),
      );
      expect(picks, 0);
      await tester.tap(find.text('Install local .wasm'));
      await tester.pumpAndSettle();
      expect(picks, 1);
      expect(backend.localWrites, 0);
      expect(find.textContaining('b' * 64), findsOneWidget);
      expect(find.text('https://local.example.org'), findsOneWidget);
      final approve = find.text('Approve & install .wasm');
      await tester.ensureVisible(approve);
      await tester.pumpAndSettle();
      backend.failLoad = true;
      await tester.tap(approve);
      await tester.pumpAndSettle();
      expect(backend.localWrites, 1);
      expect(approve, findsNothing);
      expect(
        find.textContaining('Could not reload installed sources'),
        findsOneWidget,
      );
      backend.failLoad = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(registry.entries.single.source.id, 'org.example.local');
      expect(registry.entries.single.source.effectiveOrigins, [
        'https://local.example.org',
      ]);
      expect(picks, 1);
      expect(backend.localWrites, 1);
      expect(find.byType(AddSourcePage), findsNothing);
    },
  );

  test(
    'sourceCover allows HTTP/HTTPS covers on any host and blocks invalid schemes or credentials',
    () {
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
        sourceCover(source, 'http://images.example.net/cover.png').toString(),
        'http://images.example.net/cover.png',
      );
      expect(
        sourceCover(source, 'https://router.local/cover.png').toString(),
        'https://router.local/cover.png',
      );
      expect(
        sourceCover(source, 'https://127.0.0.1/cover.png').toString(),
        'https://127.0.0.1/cover.png',
      );
      expect(
        () =>
            sourceCover(source, 'https://user:pass@cdn.example.org/cover.png'),
        throwsFormatException,
      );
      expect(
        () => sourceCover(source, 'file:///etc/passwd'),
        throwsFormatException,
      );
    },
  );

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
              iconUrl: 'https://sources.example.org/alpha.png',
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
      await tester.ensureVisible(find.text('Alpha Novels'));
      await tester.pumpAndSettle();
      expect(backend.icons, [
        (
          Uri.parse('https://sources.example.org/index.json'),
          backend.nextIndex!.sources.single,
        ),
      ]);

      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(find.textContaining('SHA-256:'), findsOneWidget);
      await tester.tap(find.text('Approve & install'));
      await tester.pumpAndSettle();
      expect(registry.find('org.example.alpha'), isNotNull);
    },
  );

  testWidgets(
    'source identity and unknown installation errors are localized without raw details',
    (tester) async {
      final backend = _FakeWasmBackend()
        ..installFailure = const SourceFailure(SourceIssue.idMismatch);
      final registry = SourceRegistry(backend, actions: backend);
      await registry.load();
      final index = WasmRepoIndex(
        repoVersion: 1,
        name: 'External',
        sources: [
          WasmRepoEntry(
            id: 'test.organized',
            name: 'Night Library',
            language: 'en',
            version: 3,
            abi: supportedWasmAbi,
            adult: false,
            origins: const ['https://library.example.org'],
            coverOrigins: const ['https://images.example.org'],
            wasmUrl: 'https://sources.example.org/source.wasm',
            sha256: 'c' * 64,
          ),
        ],
      );
      backend.nextIndex = index;
      final directory = RepositoryDirectory(
        _MemoryRepoStore(),
        fetchIndex: backend.fetchRepositoryIndex,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: AddSourcePage(
            repository: Uri.parse('https://sources.example.org/index.json'),
            directory: directory,
            initialIndex: index,
            backend: backend,
            registry: registry,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> approve() async {
        final install = find.text('Instalar');
        await tester.ensureVisible(install);
        await tester.tap(install);
        await tester.pumpAndSettle();
        for (final detail in [
          'test.organized',
          'https://library.example.org',
          'https://images.example.org',
          'c' * 64,
        ]) {
          expect(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.textContaining(detail),
            ),
            findsOneWidget,
          );
        }
        await tester.tap(find.text('Aprobar e instalar'));
        await tester.pumpAndSettle();
      }

      Future<void> reviewAgain() async {
        // A mismatched package invalidates the entire approval, including
        // the index. Only a fresh review may offer an install again.
        expect(find.text('Instalar'), findsNothing);
        final error = find.byType(SourceInstallError);
        final labels = tester.element(error).l10n;
        final review = find.descendant(
          of: error,
          matching: find.text(labels.sourceInstallReview),
        );
        await tester.ensureVisible(review);
        await tester.tap(review);
        await tester.pumpAndSettle();
        expect(error, findsNothing);
        expect(registry.entries, isEmpty);
      }

      await approve();
      expect(find.textContaining('El paquete no coincide'), findsOneWidget);
      expect(find.textContaining('source.id_mismatch'), findsNothing);
      await reviewAgain();
      backend.installFailure = const SourceFailure(
        SourceIssue.metadataMismatch,
      );
      await approve();
      expect(find.textContaining('El paquete no coincide'), findsOneWidget);
      expect(find.textContaining('source.metadata_mismatch'), findsNothing);
      await reviewAgain();
      backend.installFailure = const SourceFailure(
        SourceIssue.unavailable,
        cause: 'private-path?token=private',
      );
      await approve();
      expect(find.textContaining('No se pudo instalar'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(registry.entries, isEmpty);
    },
  );

  testWidgets(
    'a restricted local preview stays masked and file errors do not echo private details',
    (tester) async {
      final backend = _FakeWasmBackend()
        ..nextLocal = LocalWasmPreview(
          id: 'test.restricted',
          name: 'Private source',
          language: 'en',
          version: 1,
          adult: true,
          baseUrls: const ['https://private.example.org'],
          description: 'Private description',
          sha256: 'a' * 64,
          bytes: const [0, 97, 115, 109],
        );
      final registry = SourceRegistry(backend);
      await registry.setShowAdult(true);
      registry.restrictAdult(true);
      var attempts = 0;
      await tester.pumpWidget(
        _app(
          AddSourcePage(
            registry: registry,
            backend: backend,
            pickFile: () async {
              if (++attempts == 1) return Uint8List.fromList([0, 97, 115, 109]);
              throw const SourceFailure(
                SourceIssue.unavailable,
                cause: 'private-path?token=private',
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install local .wasm'));
      await tester.pumpAndSettle();
      expect(find.text('Private source'), findsNothing);
      expect(find.text('Approve & install .wasm'), findsNothing);
      expect(find.textContaining('private.example.org'), findsNothing);
      await tester.tap(find.text('Install local .wasm'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Could not open this .wasm file'),
        findsOneWidget,
      );
      expect(find.textContaining('private-path'), findsNothing);
      expect(registry.entries, isEmpty);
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
    final labels = tester.element(find.byType(RepositoriesPage)).l10n;
    expect(find.text(labels.sourceInstallEmpty), findsOneWidget);
    await tester.tap(find.text('Add repository'));
    await tester.pumpAndSettle();
    expect(find.text('IReader'), findsNothing);
    expect(find.text('LNReader'), findsNothing);
  });

  testWidgets(
    'Spanish source settings hide failure data and keep retry usable',
    (tester) async {
      final backend = _FakeWasmBackend()
        ..settingsFailure = const SourceFailure(
          SourceIssue.settingsRead,
          operation: SourceOperation.readSettings,
          cause: 'private-path?key=private-value',
        );
      final source = Source(
        id: 'test.settings',
        name: 'Fixture',
        base: Uri.https('fixture.example.test'),
        language: 'en',
        version: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: SourceSettingsPage(source: source, backend: backend),
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(SourceSettingsPage)).l10n;
      expect(find.text('Ajustes de Fixture'), findsOneWidget);
      expect(
        find.textContaining('No se pudieron leer los ajustes'),
        findsOneWidget,
      );
      expect(find.textContaining('private-'), findsNothing);
      backend.settingsFailure = null;
      await tester.tap(find.text(labels.tryAgain));
      await tester.pumpAndSettle();
      expect(find.text('No hay ajustes guardados'), findsOneWidget);
      await tester.tap(find.byTooltip('Añadir ajuste'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.save));
      await tester.pumpAndSettle();
      expect(find.textContaining('Introduce una clave'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'theme');
      await tester.enterText(find.byType(TextField).last, 'dark');
      await tester.tap(find.text(labels.save));
      await tester.pumpAndSettle();
      expect(backend.settings[source.id]!['theme'], 'dark');
      expect(find.text('theme'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.textContaining('theme'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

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
