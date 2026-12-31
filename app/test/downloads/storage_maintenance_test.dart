import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/presentation/storage_cleanup_page.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/advanced_network_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'queue_probe.dart';
import 'source_library_test.dart' show Store, TestCatalog;

final class _NetworkStore extends Store implements SourceSessionControls {
  @override
  Future<String> hostUserAgent() async => 'OmniraTest/1.0';

  @override
  Future<void> clearSession(
    Source source, {
    required bool Function() approved,
  }) async {}
}

void main() {
  testWidgets(
    'StorageCleanupPage clears image cache and resets reader defaults without touching app preferences',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.update(
        palette: Palette.gold,
        languageTag: 'en',
        size: 26,
        leading: 2.0,
        serif: false,
        showCurrentTime: true,
        bilingualMode: true,
        maxPerformanceMode: true,
        thumbnailQuality: ThumbnailQuality.medium,
        hideNovelBackdrop: true,
        relativeTime: RelativeTimeMode.long,
      );
      await settings.saveReaderOptions(
        const ReaderOptions(
          margin: 28,
          bionic: true,
          paper: 0xFFF4ECD8,
          ink: 0xFF2B2118,
        ),
      );

      final library = PreviewLibrary(empty: true);
      final service = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(settings.dispose);
      addTearDown(service.dispose);

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(home: StorageCleanupPage(service: service)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Clear cover & image cache'),
        200,
      );
      await tester.tap(find.text('Clear cover & image cache'));
      await tester.pumpAndSettle();
      final dialog = tester.element(find.byType(AlertDialog));
      expect(find.text('Cover and image cache cleared.'), findsNothing);
      await tester.tap(find.text(dialog.l10n.storageHubClean));
      await tester.pumpAndSettle();
      expect(find.text('Cover and image cache cleared.'), findsOneWidget);
      expect(find.textContaining('0 cached images'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Reset reader settings'), 200);
      await tester.tap(find.text('Reset reader settings'));
      await tester.pumpAndSettle();
      expect(find.text('Reset reader settings?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(settings.size, 26);
      expect(settings.readerOptions.bionic, isTrue);

      await tester.tap(find.text('Reset reader settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();

      expect(
        find.text('Reader settings restored to defaults.'),
        findsOneWidget,
      );
      expect(settings.size, 18);
      expect(settings.leading, 28 / 18);
      expect(settings.serif, isTrue);
      expect(settings.showPageNumber, isTrue);
      expect(settings.showCurrentTime, isFalse);
      expect(settings.bilingualMode, isFalse);
      expect(settings.readerOptions.margin, isNull);
      expect(settings.readerOptions.bionic, isFalse);
      expect(settings.readerOptions.paper, isNull);
      expect(settings.readerOptions.ink, isNull);

      expect(settings.palette, Palette.gold);
      expect(settings.languageTag, 'en');
      expect(settings.maxPerformanceMode, isTrue);
      expect(settings.thumbnailQuality, ThumbnailQuality.medium);
      expect(settings.hideNovelBackdrop, isTrue);
      expect(settings.relativeTime, RelativeTimeMode.long);
    },
  );

  testWidgets(
    'StorageCleanupPage resets library layout without touching theme or reader settings and fires onDiagnostics',
    (tester) async {
      SharedPreferences.setMockInitialValues({'grid': false});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await settings.update(
        palette: Palette.nord,
        size: 24,
        trueBlackMode: true,
        shelfView: 'sort=title',
        layout: ShelfLayout.list,
        columns: 4,
        showLibraryFab: true,
      );
      await settings.saveLibraryModes(
        LibraryModes(
          enabled: true,
          initial: LibraryMode.manga,
          visible: const [LibraryMode.manga],
          styles: const {
            LibraryMode.manga: LibraryStyle(
              layout: ShelfLayout.cover,
              columns: 6,
            ),
          },
        ),
      );
      final library = PreviewLibrary(empty: true);
      final service = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      var diagnosticsOpened = false;
      addTearDown(settings.dispose);
      addTearDown(service.dispose);

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            home: StorageCleanupPage(
              service: service,
              onDiagnostics: () => diagnosticsOpened = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Reset library layout'), 200);
      await tester.ensureVisible(find.text('Reset library layout'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset library layout'));
      await tester.pumpAndSettle();
      expect(find.text('Reset library layout?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(settings.layout, ShelfLayout.list);
      expect(settings.showLibraryFab, isTrue);
      expect(settings.libraryModes.initial, LibraryMode.manga);
      expect(settings.libraryModes.style(LibraryMode.manga).columns, 6);

      await tester.tap(find.text('Reset library layout'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(find.text('Library layout reset to defaults.'), findsOneWidget);
      expect(settings.shelfView, '');
      expect(settings.layout, ShelfLayout.compact);
      expect(settings.columns, 3);
      expect(settings.landscapeColumns, 5);
      expect(settings.showLibraryFab, isFalse);
      expect(settings.palette, Palette.nord);
      expect(settings.size, 24);
      expect(settings.trueBlackMode, isTrue);
      expect(settings.libraryModes.enabled, isFalse);
      await store.reload();
      final reopened = ReadingPreferences(store, restoreFont: false);
      addTearDown(reopened.dispose);
      expect(reopened.libraryModes.initial, LibraryMode.universal);
      expect(reopened.libraryModes.visible, containsAll(LibraryMode.values));
      expect(reopened.libraryModes.style(LibraryMode.manga).layout, isNull);
      expect(reopened.layout, ShelfLayout.compact);
      expect(reopened.landscapeColumns, 5);
      expect(reopened.palette, Palette.nord);
      expect(reopened.size, 24);
      expect(reopened.trueBlackMode, isTrue);

      await tester.scrollUntilVisible(find.text('Diagnostics'), 200);
      await tester.ensureVisible(find.text('Diagnostics'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Diagnostics'));
      await tester.pumpAndSettle();
      expect(diagnosticsOpened, isTrue);
    },
  );

  testWidgets(
    'StorageCleanupPage maintenance stays overflow-free in 320dp Arabic RTL 2x',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = ReadingPreferences(null);
      final library = PreviewLibrary(empty: true);
      final service = SourceLibrary(
        library,
        SourceRegistry(Store()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(settings.dispose);
      addTearDown(service.dispose);

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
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
            home: StorageCleanupPage(service: service),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ar = tester.element(find.byType(StorageCleanupPage)).l10n;
      await tester.scrollUntilVisible(find.text(ar.storageHubResetReader), 200);
      await tester.pumpAndSettle();
      expect(find.text(ar.storageHubClearImageCache), findsOneWidget);
      expect(find.text(ar.storageHubResetReader), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'StorageCleanupPage embeds AdvancedNetworkPage as a tab when session controls exist',
    (tester) async {
      final settings = ReadingPreferences(null);
      final library = PreviewLibrary(empty: true);
      final service = SourceLibrary(
        library,
        SourceRegistry(_NetworkStore()),
        TestCatalog(),
        QueueProbe(),
      );
      addTearDown(settings.dispose);
      addTearDown(service.dispose);

      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(home: StorageCleanupPage(service: service)),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(StorageCleanupPage)).l10n;
      expect(find.widgetWithText(Tab, s.appHomeStorage), findsOneWidget);
      expect(find.widgetWithText(Tab, s.networkAdvanced), findsOneWidget);

      await tester.tap(find.widgetWithText(Tab, s.networkAdvanced));
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedNetworkPage), findsOneWidget);
      expect(find.text('OmniraTest/1.0'), findsOneWidget);
      expect(find.text(s.networkClear), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
