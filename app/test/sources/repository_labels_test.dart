import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/presentation/repositories/repositories_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../downloads/source_library_test.dart' show Store;
import '../l10n/feature_locale.dart';

class _Pins implements RepositoryStore {
  _Pins(this.pins);
  List<RepositoryPin> pins;
  int writes = 0;
  @override
  Future<List<RepositoryPin>> load() async => pins;
  @override
  Future<void> save(List<RepositoryPin> next) async {
    writes++;
    pins = next;
  }
}

Widget _repository(_Pins store, {String language = 'es', double scale = 1}) =>
    localizedFeature(
      RepositoriesPage(
        directory: RepositoryDirectory(
          store,
          fetchIndex: (_) => throw StateError('unexpected fetch'),
        ),
        registry: SourceRegistry(Store()),
        review: (_, _, _) async => false,
      ),
      language: language,
      scale: scale,
    );

void main() {
  testWidgets(
    'Spanish repository actions preserve pins on cancellation and reject an unsafe address',
    (tester) async {
      final pin = RepositoryPin(
        name: 'Demo',
        url: 'https://demo.example.test/index.json',
        checkedAt: DateTime.utc(2026),
        count: 2,
      );
      final store = _Pins([pin]);
      await tester.pumpWidget(_repository(store));
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(RepositoriesPage)).l10n;
      expect(find.textContaining('2 fuentes'), findsOneWidget);
      expect(find.byTooltip('Actualizar Demo'), findsOneWidget);
      await tapVisible(tester, find.text('Demo'));
      await tapVisible(tester, find.text('Quitar repositorio'));
      expect(find.textContaining('Las fuentes instaladas'), findsOneWidget);
      await tapVisible(tester, find.text(s.cancel));
      expect(store.writes, 0);
      expect(store.pins, [pin]);
      await tapVisible(tester, find.text('Demo'));
      await tapVisible(tester, find.text('Editar repositorio'));
      expect(find.textContaining('contraseñas'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField).last,
        'http://invalid.example.test/index.json',
      );
      await tapVisible(tester, find.text('Guardar repositorio'));
      expect(find.textContaining('SourceFailure'), findsNothing);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(store.writes, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Demo'));
      await tapVisible(tester, find.text('Quitar repositorio'));
      await tapVisible(tester, find.text(s.remove));
      expect(store.pins, isEmpty);
      expect(store.writes, 1);
      expect(find.text(s.sourceInstallEmpty), findsOneWidget);
    },
  );

  testWidgets(
    'A narrow Arabic repository sheet exposes its controls at large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final pin = RepositoryPin(
        name: 'Demo',
        url: 'https://demo.example.test/index.json',
        enabled: false,
      );
      final store = _Pins([pin]);
      await tester.pumpWidget(_repository(store, language: 'ar', scale: 1.75));
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.text('Demo'))),
        TextDirection.rtl,
      );
      await tapVisible(tester, find.text('Demo'));
      expect(find.text('تفعيل المستودع'), findsOneWidget);
      expect(find.text('Open repository'), findsNothing);
      await tapVisible(tester, find.text('تفعيل المستودع'));
      expect(store.pins.single.enabled, isTrue);
      expect(find.byTooltip('تحديث Demo'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
