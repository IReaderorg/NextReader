import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/wasm_backend.dart';
import 'package:nextreader/features/sources/presentation/sources_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures.dart';

final class _Installed implements SourceRepository, SourceArtwork {
  final icons = <Source>[];
  final previews = <WasmRepoEntry>[];
  @override
  Future<Uint8List?> sourceIcon(Source source) async {
    icons.add(source);
    return null;
  }

  @override
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry) async {
    previews.add(entry);
    return null;
  }

  List<InstalledSource> entries = [InstalledSource(testSource, null, true)];
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<List<InstalledSource>> load() async {
    if (failRead) {
      throw const SourceFailure(
        SourceIssue.unavailable,
        cause: 'private-path?token=hidden',
      );
    }
    return List.of(entries);
  }

  @override
  Future<void> save(List<InstalledSource> next) async {
    if (failWrite) {
      throw const SourceFailure(
        SourceIssue.unavailable,
        cause: 'private-path?token=hidden',
      );
    }
    entries = List.of(next);
  }
}

Future<void> _page(
  WidgetTester tester,
  SourceRegistry registry, {
  bool discover = false,
  String language = 'es',
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      home: Scaffold(
        body: SourcesPage(
          discover: discover,
          registry: registry,
          onSave: (_, _, _, {existing}) async {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _remove(WidgetTester tester) async {
  await tester.tap(find.text(testSource.name).first);
  await tester.pumpAndSettle();
  expect(find.text('Ajustes de la fuente'), findsOneWidget);
  expect(find.text('Orígenes autorizados y SHA-256'), findsOneWidget);
  final action = find.text('Quitar fuente');
  await tester.ensureVisible(action);
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
  expect(find.text('¿Quitar Online shelf?'), findsOneWidget);
  expect(
    find.text('Los libros sin conexión seguirán en tu biblioteca.'),
    findsOneWidget,
  );
}

void main() {
  testWidgets(
    'a paused installation can be enabled in place and disabled from its sheet',
    (tester) async {
      final store = _Installed()
        ..entries = [
          InstalledSource(
            testSource,
            Uri.parse('https://sources.example.org/index.json'),
            false,
          ),
        ];
      final registry = SourceRegistry(store);
      await _page(tester, registry, discover: true);
      expect(find.text(testSource.name), findsOneWidget);
      expect(store.icons, isEmpty);
      expect(find.byType(Switch), findsOneWidget);
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(find.text('Ajustes de la fuente'), findsOneWidget);
      expect(store.icons, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(store.entries.single.enabled, isTrue);
      expect(store.icons, [testSource]);
      expect(find.byType(Switch), findsNothing);
      await tester.longPress(find.text(testSource.name));
      await tester.pumpAndSettle();
      final disable = find.text('Desactivar ${testSource.name}');
      expect(disable, findsOneWidget);
      await tester.ensureVisible(disable);
      await tester.pumpAndSettle();
      await tester.tap(disable);
      await tester.pumpAndSettle();
      expect(store.entries.single.enabled, isFalse);
      expect(find.byType(Switch), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'only enabled installed sources request local artwork in the row and management sheet',
    (tester) async {
      final store = _Installed()
        ..entries = [
          InstalledSource(
            testSource,
            Uri.parse('https://sources.example.org/index.json'),
            true,
          ),
        ];
      final registry = SourceRegistry(store);
      await _page(tester, registry);
      expect(store.icons, [testSource]);
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(store.icons, [testSource, testSource]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      await tester.tap(find.text(testSource.name));
      await tester.pumpAndSettle();
      expect(store.icons, hasLength(2));
      expect(store.previews, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Spanish Sources hub localizes both tabs, counts, search and menu',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'languageTag': 'es'});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        NextReader(library: PreviewLibrary(), preferences: prefs),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fuentes').last);
      await tester.pumpAndSettle();
      expect(find.text('Instaladas'), findsOneWidget);
      expect(find.bySemanticsLabel('Instaladas (0)'), findsOneWidget);
      expect(find.text('Disponibles'), findsOneWidget);
      expect(find.text('Installed'), findsNothing);
      expect(find.text('Available'), findsNothing);
      expect(find.text('Encuentra tu próximo libro'), findsOneWidget);
      await tester.tap(find.byTooltip('Actualizar fuentes'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Buscar fuentes'));
      await tester.pumpAndSettle();
      expect(find.text('Buscar fuentes instaladas'), findsOneWidget);
      await tester.tap(find.text('Disponibles'));
      await tester.pumpAndSettle();
      expect(find.text('Buscar fuentes disponibles'), findsOneWidget);
      expect(find.bySemanticsLabel('Disponibles (0)'), findsOneWidget);
      await tester.tap(find.byTooltip('Cerrar búsqueda'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Más opciones de fuentes'));
      await tester.pumpAndSettle();
      expect(find.text('Repositorios'), findsWidgets);
      expect(find.text('Añadir fuente o archivo .wasm'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a load error can be retried and removal needs confirmation in Spanish',
    (tester) async {
      final store = _Installed()..failRead = true;
      final registry = SourceRegistry(store);
      await _page(tester, registry);
      expect(find.text('No se pudieron cargar las fuentes.'), findsOneWidget);
      expect(find.textContaining('private-path'), findsNothing);
      store.failRead = false;
      await tester.tap(find.text('Reintentar'));
      await tester.pumpAndSettle();
      expect(find.text('Inglés'), findsOneWidget);
      await _remove(tester);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(store.entries, hasLength(1));
      await _remove(tester);
      await tester.tap(find.text('Quitar'));
      await tester.pumpAndSettle();
      expect(store.entries, isEmpty);
      expect(find.text('Añade tu primera fuente'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an old removal dialog cannot remove a new installation of the same ID',
    (tester) async {
      final store = _Installed();
      final registry = SourceRegistry(store);
      await _page(tester, registry);
      await _remove(tester);
      final replacement = InstalledSource(testSource, null, true);
      store.entries = [replacement];
      await registry.reload();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Quitar'));
      await tester.pumpAndSettle();
      expect(store.entries.single, same(replacement));
      expect(find.textContaining('Este paquete ha cambiado'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed source change keeps enabled state and hides the provider error',
    (tester) async {
      final store = _Installed()..failWrite = true;
      await _page(tester, SourceRegistry(store));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(store.entries.single.enabled, isTrue);
      expect(
        find.text('No se pudo cambiar el estado de la fuente.'),
        findsOneWidget,
      );
      expect(find.textContaining('private-path'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Persian sources expose localized pin actions and language headings',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _page(
        tester,
        SourceRegistry(_Installed()),
        discover: true,
        language: 'fa',
      );
      expect(find.text('انگلیسی'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.text('انگلیسی'))),
        TextDirection.rtl,
      );
      await tester.tap(find.byTooltip('سنجاق کردن منبع'));
      await tester.pumpAndSettle();
      expect(find.text('سنجاق‌شده‌ها'), findsOneWidget);
      expect(find.byTooltip('برداشتن سنجاق منبع'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );
}
