import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/downloads/presentation/storage_cleanup_page.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/more/presentation/more_page.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;

class _RetryLibrary extends PreviewLibrary {
  _RetryLibrary() : super(empty: true);
  bool failScan = true;

  @override
  Future<List<Book>> books() async {
    if (failScan) throw StateError('private-path?token=hidden');
    return super.books();
  }
}

Future<void> _mount(
  WidgetTester tester,
  PreviewLibrary library, {
  String language = 'es',
  bool more = false,
}) async {
  final settings = ReadingPreferences(null);
  final downloads = SourceLibrary(
    library,
    SourceRegistry(Store()),
    TestCatalog(),
    QueueProbe(),
  );
  addTearDown(settings.dispose);
  addTearDown(downloads.dispose);
  await tester.pumpWidget(
    DownloadScope(
      downloads: downloads,
      child: MaterialApp(
        locale: Locale(language),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: more
            ? Scaffold(
                body: MorePage(
                  library: library,
                  settings: settings,
                  onChanged: () {},
                ),
              )
            : const StorageCleanupPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<int> _seed(PreviewLibrary library) async {
  final catalog = TestCatalog();
  final book = await library.linkSource('preview', catalog.current);
  for (final (index, chapter) in catalog.chapters.indexed) {
    await library.storeLinked(book.id, 0, index, chapter.url, 'Saved');
  }
  await library.markRead(book.id, 0, true);
  return book.id;
}

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Spanish More and Settings open the localized storage page', (
    tester,
  ) async {
    await _mount(tester, PreviewLibrary(empty: true), more: true);
    expect(find.text('Organiza tu biblioteca'), findsOneWidget);
    expect(find.text('Cola de Descargas'), findsOneWidget);
    expect(
      find.text('Guarda una copia de tu biblioteca o restáurala'),
      findsOneWidget,
    );
    expect(find.text('Almacenamiento y limpieza'), findsOneWidget);
    expect(find.text('Storage & cleanup'), findsNothing);
    await _press(tester, find.text('Configuración'));
    await _press(tester, find.byTooltip('Buscar ajustes'));
    await tester.enterText(find.byType(TextField), 'repositorios');
    await tester.pumpAndSettle();
    expect(find.text('Repositorios'), findsOneWidget);
    expect(
      find.text('Gestiona los repositorios externos de fuentes WASM'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'notificaciones');
    await tester.pumpAndSettle();
    expect(find.text('Notificaciones y plataforma'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'limpieza');
    await tester.pumpAndSettle();
    await _press(tester, find.text('Almacenamiento y limpieza'));
    expect(find.byType(StorageCleanupPage), findsOneWidget);
    expect(find.text('Tu biblioteca está vacía'), findsOneWidget);
    expect(find.byTooltip('Volver a analizar la biblioteca'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Spanish read cleanup confirms and preserves unread copies', (
    tester,
  ) async {
    final library = PreviewLibrary(empty: true);
    final id = await _seed(library);
    await _mount(tester, library);
    expect(find.text('2/2 sin conexión · Fuente en línea'), findsOneWidget);
    final clean = find.text('Eliminar 1 descarga leída');
    await _press(tester, clean);
    expect(find.text('¿Eliminar las descargas leídas?'), findsOneWidget);
    expect(find.textContaining('marcadores'), findsOneWidget);
    await _press(tester, find.text('Cancelar'));
    expect((await library.contents(id)).every((c) => c.available), isTrue);
    await _press(tester, clean);
    await _press(tester, find.text('Eliminar'));
    expect(find.text('Se eliminó 1 capítulo descargado.'), findsOneWidget);
    expect(find.text('1/2 sin conexión · Fuente en línea'), findsOneWidget);
    final chapters = await library.contents(id);
    expect(chapters.first.available, isFalse);
    expect(chapters.last.available, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow RTL cleanup menu keeps the book title verbatim', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final library = PreviewLibrary(empty: true);
    final id = await _seed(library);
    await _mount(tester, library, language: 'fa');
    final menu = find.byTooltip('گزینه‌های پاک‌سازی کتاب');
    final context = tester.element(menu);
    expect(Directionality.of(context), TextDirection.rtl);
    final two = context.l10n.formatNumber(2);
    await _press(tester, menu);
    await _press(tester, find.text('حذف همهٔ بارگیری‌ها ($two)'));
    expect(find.text('بارگیری‌های «Waves» حذف شوند؟'), findsOneWidget);
    await _press(tester, find.text('لغو'));
    expect((await library.contents(id)).every((c) => c.available), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scan failures stay private and offer a localized retry', (
    tester,
  ) async {
    final library = _RetryLibrary();
    await _mount(tester, library);
    expect(find.text('No se pudo analizar el almacenamiento'), findsOneWidget);
    expect(find.textContaining('private-path'), findsNothing);
    library.failScan = false;
    await _press(tester, find.text('Reintentar'));
    expect(find.text('Tu biblioteca está vacía'), findsOneWidget);
    await _press(tester, find.byTooltip('Volver a analizar la biblioteca'));
    expect(tester.takeException(), isNull);
  });
}
