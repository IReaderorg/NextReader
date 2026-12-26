import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/domain/storage_cleanup.dart';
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
  Future<StoragePage> storagePage({String? cursor, int limit = 128}) async {
    if (failScan) throw StateError('private-path?token=hidden');
    return super.storagePage(cursor: cursor, limit: limit);
  }
}

class _StorageProbe extends PreviewLibrary {
  _StorageProbe() : super(empty: true);

  final cursors = <String?>[];
  int previews = 0;
  int commits = 0;
  DownloadIssue? issue;
  Future<void>? pendingReview;

  @override
  Future<List<Book>> books() => throw StateError('Unexpected shelf scan');

  @override
  Future<List<ChapterInfo>> contents(int id) =>
      throw StateError('Unexpected per-book scan');

  @override
  Future<StoragePage> storagePage({String? cursor, int limit = 128}) {
    cursors.add(cursor);
    return super.storagePage(cursor: cursor, limit: 1);
  }

  @override
  Future<StoragePreview> storagePreview({
    int? bookId,
    required bool onlyReadChapters,
  }) async {
    previews++;
    await pendingReview;
    return super.storagePreview(
      bookId: bookId,
      onlyReadChapters: onlyReadChapters,
    );
  }

  @override
  Future<int> storageCleanup(StoragePreview preview) async {
    commits++;
    if (issue case final failure?) throw DownloadException(failure);
    return super.storageCleanup(preview);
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

Future<void> _reveal(
  WidgetTester tester,
  Finder target, {
  double delta = 200,
}) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      delta,
      scrollable: find.byType(Scrollable).first,
    );
  } else {
    await tester.ensureVisible(target);
  }
  await tester.pumpAndSettle();
}

Future<void> _press(
  WidgetTester tester,
  Finder target, {
  double delta = 200,
}) async {
  await _reveal(tester, target, delta: delta);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Spanish More and Settings open the localized storage page', (
    tester,
  ) async {
    await _mount(tester, PreviewLibrary(empty: true), more: true);
    await _reveal(tester, find.text('Organiza tu biblioteca'));
    expect(find.text('Organiza tu biblioteca'), findsOneWidget);
    expect(find.text('Cola de Descargas'), findsOneWidget);
    expect(
      find.text('Guarda una copia de tu biblioteca o restáurala'),
      findsOneWidget,
    );
    expect(find.text('Almacenamiento y limpieza'), findsOneWidget);
    expect(find.text('Storage & cleanup'), findsNothing);
    await _press(tester, find.text('Configuración'), delta: -200);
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
    final approve = find.descendant(
      of: find.byType(AlertDialog),
      matching: clean,
    );
    expect(approve, findsOneWidget);
    await _press(tester, approve);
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
    await _reveal(tester, menu);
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

  testWidgets('one page call at a time without the per-book fallback', (
    tester,
  ) async {
    final library = _StorageProbe();
    await _seed(library);
    await library.saveBook('Local', 'Autor', [
      (title: 'Capítulo', text: 'Local'),
    ]);
    await _mount(tester, library);
    expect(library.cursors, [null]);
    final strings = tester.element(find.byType(StorageCleanupPage)).l10n;
    await _press(tester, find.text(strings.nextPage));
    expect(library.cursors.length, 2);
    expect(library.cursors.last, isNotNull);
    expect(find.text('Local'), findsOneWidget);
    expect(find.text(strings.nextPage), findsNothing);
    expect(find.byTooltip(strings.storageHubBookActions), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a protected library explains why cleanup is disabled', (
    tester,
  ) async {
    final library = PreviewLibrary(empty: true);
    await library.saveBook('Local', 'Autor', [
      (title: 'Capítulo', text: 'Personal'),
    ]);
    await _mount(tester, library);
    expect(
      find.textContaining('Las copias locales y sin verificar'),
      findsOneWidget,
    );
    final strings = tester.element(find.byType(StorageCleanupPage)).l10n;
    expect(find.byTooltip(strings.storageHubBookActions), findsNothing);
    final clean = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text(strings.storageHubNoRead),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ),
    );
    expect(clean.onPressed, isNull);
  });

  testWidgets('a late preview cannot reopen cleanup after Back', (
    tester,
  ) async {
    final pending = Completer<void>();
    final library = _StorageProbe()..pendingReview = pending.future;
    await _seed(library);
    await _mount(tester, library, more: true);
    await _press(tester, find.text('Almacenamiento y limpieza'));
    await tester.tap(find.text('Eliminar 1 descarga leída'));
    await tester.pump();
    expect(library.previews, 1);
    await tester.binding.handlePopRoute();
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('¿Eliminar las descargas leídas?'), findsNothing);
    expect(find.byType(StorageCleanupPage), findsNothing);
    expect(library.commits, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancel and stale approval never report success', (tester) async {
    final library = _StorageProbe();
    final id = await _seed(library);
    await _mount(tester, library);
    final clean = find.text('Eliminar 1 descarga leída');
    await _press(tester, clean);
    expect(library.previews, 1);
    expect(library.commits, 0);
    // Reviewing a finished preview is idle, but must not permit a second scan.
    expect(
      find.byType(LinearProgressIndicator, skipOffstage: false),
      findsNothing,
    );
    final rescan = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(rescan).onPressed, isNull);
    await _press(tester, find.text('Cancelar'));
    expect(tester.widget<IconButton>(rescan).onPressed, isNotNull);
    expect(library.commits, 0);
    library.issue = DownloadIssue.stale;
    await _press(tester, clean);
    final approve = find.descendant(
      of: find.byType(AlertDialog),
      matching: clean,
    );
    expect(approve, findsOneWidget);
    await _press(tester, approve);
    expect(library.previews, 2);
    expect(library.commits, 1);
    expect(find.textContaining('Han cambiado las descargas'), findsOneWidget);
    expect(find.text('Se eliminó 1 capítulo descargado.'), findsNothing);
    expect((await library.read(id, 0)).text, 'Saved');
    expect(library.cursors, [null, null]);
  });
}
