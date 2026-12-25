import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/motion.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_queries.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../support/category_rules_fixture.dart';

class _CountingLibrary extends PreviewLibrary {
  int queries = 0;
  Completer<void>? gate;

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 200,
  }) async {
    queries++;
    if (gate != null) await gate!.future;
    return super.queryShelf(view, search: search, limit: limit);
  }
}

Future<void> _openMenu(WidgetTester tester) async {
  final tooltip = tester.element(find.byType(LibraryShelf)).l10n.moreOptions;
  await tester.tap(find.byTooltip(tooltip));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'Library overflow menu exposes M3 icons and wires every real action',
    (tester) async {
      final library = _CountingLibrary();
      final settings = ReadingPreferences(null);
      final services = AppServices.create(
        categoryRules: CategoryRulesFixture(library),
      );
      final downloads = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(services.dispose);
      addTearDown(settings.dispose);
      addTearDown(downloads.dispose);

      var refreshedLibrary = 0;
      var imported = 0;
      var synced = 0;
      Book? openedBook;

      await tester.pumpWidget(
        AppServicesScope(
          services: services,
          child: DownloadScope(
            downloads: downloads,
            child: MaterialApp(
              home: Scaffold(
                body: LibraryShelf(
                  library: library,
                  settings: settings,
                  open: (book, _) async => openedBook = book,
                  onImport: () => imported++,
                  onSources: () {},
                  onSync: () => synced++,
                  onRefresh: () async => refreshedLibrary++,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final initialQueries = library.queries;

      final s = tester.element(find.byType(LibraryShelf)).l10n;
      await _openMenu(tester);
      expect(find.text(s.updateAllBooks), findsOneWidget);
      expect(find.text(s.updateCategory), findsOneWidget);
      expect(find.text(s.importFile), findsOneWidget);
      expect(find.text(s.categories), findsOneWidget);
      expect(find.text(s.openRandom), findsOneWidget);
      expect(find.text(s.cloudTitle), findsOneWidget);
      expect(find.text(s.refresh), findsOneWidget);
      expect(find.byIcon(Icons.update_rounded), findsOneWidget);
      expect(find.byIcon(Icons.cloud_sync_outlined), findsOneWidget);
      expect(find.byIcon(Icons.shuffle_rounded), findsOneWidget);

      await tester.tap(find.text(s.updateAllBooks));
      await tester.pumpAndSettle();
      expect(refreshedLibrary, 1);

      await _openMenu(tester);
      await tester.tap(find.text(s.importFile));
      await tester.pumpAndSettle();
      expect(imported, 1);

      await _openMenu(tester);
      await tester.tap(find.text(s.cloudTitle));
      await tester.pumpAndSettle();
      expect(synced, 1);

      await _openMenu(tester);
      await tester.tap(find.text(s.openRandom));
      await tester.pumpAndSettle();
      expect(openedBook, isNotNull);

      await _openMenu(tester);
      await tester.tap(find.text(s.refresh));
      await tester.pumpAndSettle();
      expect(library.queries, greaterThan(initialQueries));
      expect(refreshedLibrary, 1);
    },
  );

  testWidgets('Library loading spinner honors disableLoadingAnimations', (
    tester,
  ) async {
    final library = _CountingLibrary()..gate = Completer<void>();
    final settings = ReadingPreferences(null);
    await settings.update(disableLoadingAnimations: true);
    final services = AppServices.create(
      categoryRules: CategoryRulesFixture(library),
    );
    addTearDown(services.dispose);
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      AppServicesScope(
        services: services,
        child: ReadingScope(
          preferences: settings,
          child: MaterialApp(
            home: Scaffold(
              body: LibraryShelf(
                library: library,
                settings: settings,
                open: (_, _) async {},
                onImport: () {},
                onSources: () {},
                onRefresh: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(LoadingSpinner), findsOneWidget);
    final indicator = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(indicator.value, isNotNull);

    library.gate!.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Library overflow menu stays overflow-free in 320dp Arabic RTL 2x',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = _CountingLibrary();
      final settings = ReadingPreferences(null);
      final services = AppServices.create(
        categoryRules: CategoryRulesFixture(library),
      );
      final downloads = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(services.dispose);
      addTearDown(settings.dispose);
      addTearDown(downloads.dispose);

      await tester.pumpWidget(
        AppServicesScope(
          services: services,
          child: DownloadScope(
            downloads: downloads,
            child: MaterialApp(
              locale: const Locale('ar'),
              supportedLocales: AppStrings.supportedLocales,
              localizationsDelegates: AppStrings.delegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2.0)),
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: child!,
                ),
              ),
              home: Scaffold(
                body: LibraryShelf(
                  library: library,
                  settings: settings,
                  open: (_, _) async {},
                  onImport: () {},
                  onSources: () {},
                  onSync: () {},
                  onRefresh: () async {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _openMenu(tester);
      expect(tester.takeException(), isNull);
    },
  );
}
