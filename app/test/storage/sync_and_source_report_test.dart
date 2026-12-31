import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_diagnostics.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/source_report_sheet.dart';
import 'package:omnira/features/sources/presentation/sources_page.dart';
import 'package:omnira/features/storage/domain/sync_config.dart';
import 'package:omnira/features/storage/presentation/sync_backup_page.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

final _source = InstalledSource(
  Source(
    id: 'org.example.novel',
    name: 'Private archive',
    base: Uri.parse('https://user:password@old.example/private?token=secret'),
    language: 'es',
    version: 1,
    sha256: 'a' * 64,
    origins: const ['https://old.example/protected'],
    coverOrigins: const ['https://old.example/image?key=secret'],
  ),
  Uri.parse(
    'https://user:password@repo.example/index.json?token=secret#hidden',
  ),
  false,
);

SourceDiagnostics _report({
  String id = 'org.example.novel',
  bool local = false,
  String? hash,
}) => SourceDiagnostics(
  id: id,
  version: 2,
  language: 'en',
  enabled: true,
  sha256: hash ?? 'b' * 64,
  localInstall: local,
  baseOrigin: local ? null : 'https://novel.example',
  repositoryOrigin: local ? null : 'https://repo.example',
  approvedOrigins: local ? const [] : const ['https://novel.example'],
  coverOrigins: local ? const [] : const ['https://cdn.example'],
);

class _SourceReports implements SourceDiagnosticsReader {
  _SourceReports(this.fetch);

  Future<SourceDiagnostics> Function() fetch;
  final ids = <String>[];

  @override
  Future<SourceDiagnostics> sourceDiagnostics(String sourceId) {
    ids.add(sourceId);
    return fetch();
  }
}

class _ScopedBackend extends _SourceReports implements WasmSourceBackend {
  _ScopedBackend() : super(() async => _report());

  final settings = <String>[];
  final repositories = <Uri>[];

  @override
  Future<List<InstalledSource>> load() async => [_source];

  @override
  Future<List<SourceSetting>> getSettings(String sourceId) async {
    settings.add(sourceId);
    return [];
  }

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async {
    repositories.add(url);
    throw StateError('sensitive backend details $url');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

enum _RecoveryResult { installed, wrongPackage, staleRegistry, staleReport }

class _RecoveryBackend extends _ScopedBackend {
  _RecoveryBackend([this.outcome = _RecoveryResult.installed]);

  final _RecoveryResult outcome;
  final installs = <WasmRepoEntry>[];
  InstalledSource current = _source;
  Uri? approvedRepository;
  List<String>? approved;
  List<String>? approvedCovers;

  WasmRepoEntry _entry(String id, String name) => WasmRepoEntry(
    id: id,
    name: name,
    language: 'en',
    version: 2,
    abi: supportedWasmAbi,
    adult: false,
    origins: const ['https://novel.example'],
    coverOrigins: const ['https://cdn.example'],
    wasmUrl: 'https://repo.example/$id.wasm?token=secret',
    sha256: 'c' * 64,
  );

  @override
  Future<List<InstalledSource>> load() async => [current];

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async {
    repositories.add(url);
    return WasmRepoIndex(
      repoVersion: 1,
      name: 'Repository',
      sources: [
        _entry('unrelated.source', 'Unrelated source'),
        _entry(_source.source.id, 'Current source'),
      ],
    );
  }

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async {
    installs.add(entry);
    approvedRepository = repository;
    approved = approvedOrigins;
    approvedCovers = coverOrigins;
    final installed = Source(
      id: outcome == _RecoveryResult.wrongPackage
          ? 'unrelated.source'
          : entry.id,
      name: entry.name,
      base: Uri.parse(entry.origins.first),
      language: entry.language,
      version: entry.version,
      sha256: entry.sha256,
      origins: approvedOrigins,
      coverOrigins: coverOrigins,
    );
    if (outcome != _RecoveryResult.staleRegistry) {
      current = InstalledSource(installed, repository, true);
    }
    if (outcome != _RecoveryResult.staleReport) {
      fetch = () async => _report(hash: entry.sha256);
    }
    return installed;
  }
}

Future<void> _recover(WidgetTester tester) async {
  final recover = find.text(tester.element(_preview).l10n.sourceReportRecover);
  await tester.ensureVisible(recover);
  await tester.pumpAndSettle();
  await tester.tap(recover);
  await tester.pumpAndSettle();
}

final _preview = find.byKey(const ValueKey('source-report-preview'));

String _previewText(WidgetTester tester) =>
    tester.widget<SelectableText>(_preview).data!;

Future<List<String>> _showReport(
  WidgetTester tester,
  _SourceReports? reader, {
  SourceRegistry? registry,
  String language = 'en',
  bool clipboardDenied = false,
}) async {
  final copied = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      if (clipboardDenied) throw PlatformException(code: 'private-error');
      copied.add((call.arguments as Map<Object?, Object?>)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );

  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      theme: ThemeData.dark(),
      builder: (context, child) => MediaQuery.withClampedTextScaling(
        minScaleFactor: 1.25,
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showSourceReportSheet(
              context,
              _source,
              reader: reader,
              registry: registry,
            ),
            child: const Text('Open report'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open report'));
  await tester.pumpAndSettle();
  return copied;
}

void main() {
  testWidgets(
    'LAN and Supabase edits preserve manual cover and dormant schedule choices',
    (tester) async {
      final store = SyncConfigFixture();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: SyncAndBackupPage(store: store, cloudStore: CloudFixture()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sync & Cloud Backup'), findsOneWidget);
      await tester.tap(find.text('WiFi Sync'));
      await tester.pumpAndSettle();
      final command = find.widgetWithText(
        TextButton,
        'Copy LAN command (0.0.0.0:18787)',
      );
      expect(tester.widget<TextButton>(command).enabled, isFalse);
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      store.next = const SyncConfig(revision: 1, wifiSyncEnabled: true);
      await tester.ensureVisible(find.text('Enable LAN WiFi access'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enable LAN WiFi access'));
      await tester.pumpAndSettle();
      expect(store.wifi, isTrue);
      await tester.ensureVisible(command);
      await tester.pumpAndSettle();
      await tester.tap(command);
      await tester.pumpAndSettle();
      expect(copied, './tool/dev.ps1 serve -Lan -Bind 0.0.0.0:18787');

      await tester.tap(find.text('Sync & Cloud Backup'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Supabase project URL'),
        'https://reader.supabase.co',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Supabase anon key'),
        'public-anon-token',
      );
      await tester.ensureVisible(find.text('Save Supabase'));
      await tester.pumpAndSettle();
      store.next = const SyncConfig(
        revision: 2,
        singleUrl: 'https://reader.supabase.co',
        hasSingleKey: true,
        configured: true,
        wifiSyncEnabled: true,
      );
      await tester.tap(find.text('Save Supabase'));
      await tester.pumpAndSettle();

      expect(store.calls, [('update', 0), ('project', 1)]);
      expect(store.urls, ['https://reader.supabase.co']);
      expect(store.keys, ['public-anon-token']);
      final savedKey = tester.widget<TextField>(
        find.byKey(const ValueKey('sync-project-key')),
      );
      expect(savedKey.controller!.text, isEmpty);
      expect(find.text('Your Supabase project is configured.'), findsOneWidget);
      await tester.tap(find.text('Backup and restore'));
      await tester.pumpAndSettle();
      expect(find.text('Scheduled local backups'), findsNothing);
      expect(find.text('Include book covers'), findsOneWidget);
      expect(store.scheduled, isNull);
      expect(store.interval, isNull);
      expect(store.covers, isNull);
    },
  );

  testWidgets('WiFi controls follow the selected interface language', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: SyncAndBackupPage(
          store: SyncConfigFixture(),
          cloudStore: CloudFixture(),
          focusWifi: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sincronización WiFi'), findsOneWidget);
    expect(find.text('Activar el acceso por WiFi local'), findsOneWidget);
    expect(find.text('Save Supabase'), findsNothing);
  });

  testWidgets('Only the redacted preview reaches the clipboard', (
    tester,
  ) async {
    final reader = _SourceReports(() async => _report());
    final copied = await _showReport(tester, reader);
    expect(find.text('Source report'), findsOneWidget);
    expect(find.text('Private archive'), findsOneWidget);
    expect(find.text('Recover / reinstall'), findsOneWidget);
    expect(find.text('Source settings'), findsOneWidget);
    expect(copied, isEmpty);
    final text = _previewText(tester);
    expect(text, contains('ID: org.example.novel'));
    expect(text, contains('Version: 2'));
    expect(text, contains('https://novel.example'));
    expect(text, contains('https://repo.example'));
    expect(text, contains('https://cdn.example'));
    expect(text, contains('SHA-256: ${'b' * 64}'));
    for (final secret in [
      'Private archive',
      'user',
      'password',
      'old.example',
      'secret',
      'index.json',
      'hidden',
      '/protected',
      'token',
      'a' * 64,
    ]) {
      expect(text, isNot(contains(secret)));
    }
    await tester.tap(find.byTooltip('Copy source report'));
    await tester.pumpAndSettle();
    expect(copied, [text]);
    expect(reader.ids, [_source.source.id, _source.source.id]);
    expect(find.text('Report copied.'), findsOneWidget);
  });

  testWidgets('Changed diagnostics require reviewing the new preview', (
    tester,
  ) async {
    final reader = _SourceReports(() async => _report());
    final copied = await _showReport(tester, reader);
    reader.fetch = () async => _report(hash: 'c' * 64);
    await tester.tap(find.byTooltip('Copy source report'));
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    expect(find.textContaining('Review the updated report'), findsOneWidget);
    final text = _previewText(tester);
    expect(text, contains('c' * 64));
    await tester.ensureVisible(find.text('Copy report'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy report'));
    await tester.pumpAndSettle();
    expect(copied, [text]);
  });

  testWidgets('A failed or mismatched read clears the preview until retry', (
    tester,
  ) async {
    final reader = _SourceReports(() async => _report());
    final copied = await _showReport(tester, reader, language: 'es');
    reader.fetch = () async => throw StateError('sensitive backend details');
    await tester.tap(find.byTooltip('Copiar informe de la fuente'));
    await tester.pumpAndSettle();
    expect(_preview, findsNothing);
    expect(find.textContaining('sensitive'), findsNothing);
    expect(find.text('No se pudo cargar el informe.'), findsOneWidget);
    expect(copied, isEmpty);
    reader.fetch = () async => _report(id: 'another.id');
    await tester.tap(
      find.text(
        tester.element(find.text('No se pudo cargar el informe.')).l10n.retry,
      ),
    );
    await tester.pumpAndSettle();
    expect(_preview, findsNothing);
    reader.fetch = () async => _report();
    await tester.tap(
      find.text(
        tester.element(find.text('No se pudo cargar el informe.')).l10n.retry,
      ),
    );
    await tester.pumpAndSettle();
    expect(_previewText(tester), contains('Versión: 2'));
    expect(copied, isEmpty);
  });

  testWidgets(
    'Local reports handle missing data and copy failure in narrow RTL',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final reader = _SourceReports(() async => _report(local: true, hash: ''));
      final copied = await _showReport(
        tester,
        reader,
        language: 'ar',
        clipboardDenied: true,
      );
      expect(Directionality.of(tester.element(_preview)), TextDirection.rtl);
      final text = _previewText(tester);
      expect(text, contains('ملف WASM محلي'));
      expect(text, isNot(contains('https://')));
      expect(text, isNot(contains('SHA-256')));
      expect(find.byIcon(Icons.healing_rounded), findsNothing);
      await tester.tap(find.byTooltip('نسخ تقرير المصدر'));
      await tester.pumpAndSettle();
      expect(copied, isEmpty);
      expect(find.textContaining('private-error'), findsNothing);
      expect(
        find.text(tester.element(_preview).l10n.copyFailed),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Sources opens the scoped report from the Spanish menu', (
    tester,
  ) async {
    final backend = _ScopedBackend();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: SourcesPage(
            discover: false,
            registry: SourceRegistry(backend),
            onSave: (_, _, _, {existing}) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private archive'));
    await tester.pumpAndSettle();
    final action = find.text('Informe y recuperación de la fuente');
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(backend.ids, [_source.source.id]);
    expect(find.text('Informe de la fuente'), findsOneWidget);
    expect(_previewText(tester), contains('Versión: 2'));
    expect(_previewText(tester), isNot(contains('secret')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Closing during a second read cancels the copy', (tester) async {
    final reader = _SourceReports(() async => _report());
    final copied = await _showReport(tester, reader);
    final pending = Completer<SourceDiagnostics>();
    reader.fetch = () => pending.future;
    await tester.tap(find.byTooltip('Copy source report'));
    await tester.pump();
    expect(reader.ids, hasLength(2));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    pending.complete(_report());
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'recovery approves only the requested source and verifies its installation',
    (tester) async {
      final backend = _RecoveryBackend();
      final copied = await _showReport(
        tester,
        null,
        registry: SourceRegistry(backend),
      );
      await _recover(tester);
      expect(find.text('Unrelated source'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
      Finder detail(String value) => find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining(value),
      );
      expect(detail('ID: ${_source.source.id}'), findsOneWidget);
      expect(detail('https://cdn.example'), findsOneWidget);
      expect(detail('https://novel.example'), findsOneWidget);
      expect(detail('c' * 64), findsOneWidget);
      expect(backend.installs, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(backend.installs, isEmpty);
      await _recover(tester);
      await tester.tap(find.text('Approve & install'));
      await tester.pumpAndSettle();
      expect(backend.installs.single.id, _source.source.id);
      expect(backend.approvedRepository, _source.repository);
      expect(backend.approved, ['https://novel.example']);
      expect(backend.approvedCovers, ['https://cdn.example']);
      expect(find.text('Installation complete.'), findsOneWidget);
      expect(_previewText(tester), contains('c' * 64));
      expect(copied, isEmpty);
    },
  );

  testWidgets(
    'a changed installation invalidates a pending approval in Spanish',
    (tester) async {
      final backend = _RecoveryBackend();
      final registry = SourceRegistry(backend);
      await registry.load();
      await _showReport(tester, null, language: 'es', registry: registry);
      await _recover(tester);
      expect(find.text('Aprobar e instalar'), findsOneWidget);
      backend.current = InstalledSource(
        _source.source,
        _source.repository,
        true,
      );
      await registry.reload();
      await tester.tap(find.text('Aprobar e instalar'));
      await tester.pumpAndSettle();
      expect(backend.installs, isEmpty);
      expect(find.textContaining('Este paquete ha cambiado'), findsOneWidget);
    },
  );

  for (final result in _RecoveryResult.values.skip(1)) {
    testWidgets('recovery cannot claim success after ${result.name}', (
      tester,
    ) async {
      final backend = _RecoveryBackend(result);
      await _showReport(tester, null, registry: SourceRegistry(backend));
      await _recover(tester);
      await tester.tap(find.text('Approve & install'));
      await tester.pumpAndSettle();
      expect(backend.installs.single.id, _source.source.id);
      expect(find.text('Installation complete.'), findsNothing);
      expect(
        find.textContaining('Could not verify the installation'),
        findsOneWidget,
      );
      expect(find.textContaining('secret'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Settings and recovery use the same backend as diagnostics', (
    tester,
  ) async {
    final backend = _ScopedBackend();
    final copied = await _showReport(
      tester,
      null,
      registry: SourceRegistry(backend),
    );
    expect(backend.ids, [_source.source.id]);
    final settings = find.text('Source settings');
    await tester.ensureVisible(settings);
    await tester.pumpAndSettle();
    await tester.tap(settings);
    await tester.pumpAndSettle();
    expect(backend.settings, [_source.source.id]);
    backend.fetch = () async => _report(hash: 'f' * 64);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(_previewText(tester), contains('f' * 64));
    final recovery = find.text('Recover / reinstall');
    await tester.ensureVisible(recovery);
    await tester.pumpAndSettle();
    await tester.tap(recovery);
    await tester.pumpAndSettle();
    expect(backend.repositories, [_source.repository]);
    expect(
      find.textContaining('Could not check the repository'),
      findsOneWidget,
    );
    expect(find.textContaining('sensitive'), findsNothing);
    expect(find.textContaining('secret'), findsNothing);
    expect(copied, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
