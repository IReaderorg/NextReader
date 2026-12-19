import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/migration/presentation/migration_dialog.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../l10n/feature_locale.dart';
import 'restored.dart';

void main() {
  testWidgets(
    'Spanish migration can cancel undo and leave a chapter unmatched without applying changes',
    (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final library = Restored();
      final book = await library.importBook();
      await library.registry.install([library.source], null);
      addTearDown(library.service.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMigration(
                  context,
                  book: book,
                  service: library.service,
                  revision: 1,
                  origin: (
                    sourceId: null,
                    bookUrl: null,
                    legacySourceId: null,
                    legacyBookKey: null,
                    canUndo: true,
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.text('Open')).l10n;
      Future<void> tap(String label) =>
          tapVisible(tester, find.text(label).last);
      await tap('Open');
      await tap('Deshacer migración');
      expect(
        find.textContaining('Se detendrán las descargas pendientes'),
        findsOneWidget,
      );
      await tap(labels.cancel);
      expect(library.undo, isFalse);
      await tap('Online shelf');
      await tap('Buscar libro');
      await tap('Waves');
      expect(find.text('Revisar capítulos'), findsOneWidget);
      expect(find.textContaining('1 nota'), findsOneWidget);
      expect(find.textContaining('1 matched'), findsNothing);
      await tap('Spring');
      await tap('Dejar sin vincular');
      expect(find.textContaining('Sin vincular'), findsWidgets);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, labels.migrate),
            )
            .onPressed,
        isNull,
      );
      await tapVisible(tester, find.byTooltip(labels.close));
      expect(library.applied, isNull);
      expect(library.catalog.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
