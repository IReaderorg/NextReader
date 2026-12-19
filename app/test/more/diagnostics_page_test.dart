import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/more/presentation/diagnostics_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/library_diagnostics.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

class _Sources implements SourceRepository {
  bool fail = false;
  @override
  Future<List<InstalledSource>> load() async {
    if (fail) throw StateError('unreadable private registry');
    return [
      for (final id in ['active', 'disabled', 'hidden'])
        InstalledSource(
          Source(
            id: id,
            name: id,
            base: Uri.https('example.test'),
            language: 'en',
            version: 1,
            adult: id == 'hidden',
          ),
          null,
          id != 'disabled',
        ),
    ];
  }

  @override
  Future<void> save(List<InstalledSource> entries) =>
      throw UnsupportedError('read only');
}

class _HealthStore extends PreviewLibrary {
  final calls = <bool>[];
  LibraryHealth result = LibraryHealth.timedOut;

  @override
  Future<List<Book>> books() =>
      throw StateError('Diagnostics must never load book records');

  @override
  Future<LibraryDiagnostics> libraryDiagnostics({
    required bool checkIntegrity,
  }) async {
    calls.add(checkIntegrity);
    final status = checkIntegrity ? result : LibraryHealth.counted;
    return LibraryDiagnostics(
      status,
      schemaVersion: 23,
      counts: status == LibraryHealth.timedOut
          ? null
          : (
              books: 501,
              linkedBooks: 21,
              chapters: 1200,
              downloadedChapters: 120,
              unreadChapters: 23,
              categories: 3,
              queuedDownloads: 4,
            ),
    );
  }
}

void main() {
  testWidgets(
    'a cold launch counts visible sources and a failed reload clears stale counts',
    (tester) async {
      final library = _HealthStore();
      final sources = _Sources();
      final registry = SourceRegistry(sources);
      await tester.binding.setSurfaceSize(const Size(620, 1500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: DiagnosticsPage(library: library, registry: registry),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(DiagnosticsPage)).l10n;
      final count = find.text(s.diagnosticsSourceCounts(1, 2));
      expect(count, findsOneWidget);
      await registry.setShowAdult(true);
      await tester.pumpAndSettle();
      expect(find.text(s.diagnosticsSourceCounts(2, 3)), findsOneWidget);
      registry.restrictAdult(true);
      await tester.pumpAndSettle();
      expect(count, findsOneWidget);
      sources.fail = true;
      await tester.tap(find.text(s.diagnosticsReload));
      await tester.pumpAndSettle();
      expect(count, findsNothing);
      expect(find.text(s.diagnosticsReloadFailed), findsOneWidget);
      expect(find.text(s.diagnosticsBooks(501, 21)), findsOneWidget);
      expect(find.textContaining('private registry'), findsNothing);
      sources.fail = false;
      await tester.tap(find.text(s.diagnosticsReload));
      await tester.pumpAndSettle();
      expect(count, findsOneWidget);
      expect(library.calls, [false]);
    },
  );

  testWidgets(
    'a timed-out check is retryable and only a completed probe reports success',
    (tester) async {
      final library = _HealthStore();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: DiagnosticsPage(
            library: library,
            registry: SourceRegistry(_Sources()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(DiagnosticsPage)).l10n;
      expect(find.text('Diagnóstico'), findsOneWidget);
      expect(
        s.diagnosticsBooks(2, 1),
        '2 en total · 1 con fuente · 1 sin fuente',
      );
      expect(s.diagnosticsSourceCounts(1, 1), 'Fuentes activas 1 · Visibles 1');
      expect(library.calls, [false]);
      expect(find.text(s.diagnosticsBooks(501, 21)), findsOneWidget);
      final check = find.text('Comprobar integridad');
      await tester.scrollUntilVisible(check, 120);
      await tester.ensureVisible(check);
      await tester.pumpAndSettle();
      await tester.tap(check);
      await tester.pumpAndSettle();
      expect(find.text(s.diagnosticsTimedOut), findsOneWidget);
      expect(find.text(s.diagnosticsHealthy), findsNothing);
      library.result = LibraryHealth.healthy;
      await tester.scrollUntilVisible(check, 120);
      await tester.ensureVisible(check);
      await tester.pumpAndSettle();
      await tester.tap(check);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(s.diagnosticsHealthy));
      await tester.pumpAndSettle();
      expect(library.calls, [false, true, true]);
      expect(find.text(s.diagnosticsHealthy), findsOneWidget);
    },
  );

  testWidgets(
    'DiagnosticsPage shows live library metrics and copies sanitized report',
    (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final library = PreviewLibrary();
      await tester.binding.setSurfaceSize(const Size(360, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: DiagnosticsPage(
            library: library,
            registry: SourceRegistry(_Sources()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Diagnostics'), findsOneWidget);
      expect(find.text('Library health'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('External WASM sources'), 150);
      expect(find.text('External WASM sources'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Copy diagnostic report'), 200);
      await tester.tap(find.text('Copy diagnostic report'));
      await tester.pumpAndSettle();

      expect(copied, isNotNull);
      expect(copied, contains('NextReader Diagnostics'));
      expect(copied, contains('Books:'));
      expect(copied, contains('External WASM sources: 1 enabled · 2 visible'));
      expect(copied!.toLowerCase(), isNot(contains('lock:')));
      expect(copied!.toLowerCase(), isNot(contains('backup destination')));
      expect(copied, isNot(contains('App storage')));
      expect(copied, isNot(contains('An Atlas of Rain')));
    },
  );
}
