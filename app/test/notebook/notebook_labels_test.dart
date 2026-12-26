import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'memory_notebook.dart';

void main() {
  testWidgets(
    'Spanish notebook keeps highlight indices and draft after a stale save',
    (tester) async {
      final store = MemoryNotebook();
      await store.annotate(4, 2, 0, 4, 'Demo', 'Note', 1);
      store.stale = true;
      await tester.pumpWidget(
        MaterialApp(
          locale: AppStrings.localeFor('es'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          localeListResolutionCallback: AppStrings.resolve,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showNotebook(context, notebook: store, bookId: 4),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder item) async {
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
      }

      await tester.pumpAndSettle();
      final labels = tester.element(find.text('Open')).l10n;
      await tap(find.text('Open'));
      expect(find.bySemanticsLabel('Verde'), findsOneWidget);
      await tap(find.byTooltip(labels.edit));
      expect(find.text('Editar nota'), findsOneWidget);
      expect(find.text('Yellow'), findsNothing);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Verde'))
            .selected,
        isTrue,
      );
      await tap(find.text('Morado'));
      final draft = find.byKey(const ValueKey('notebook-draft'));
      expect(tester.widget<TextField>(draft).controller!.text, 'Note');
      await tester.enterText(draft, 'Draft');
      await tester.pumpAndSettle();
      await tap(find.text(labels.save));
      expect(
        find.textContaining('Es posible que la nota haya cambiado'),
        findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
      expect(find.text('Draft'), findsOneWidget);
      expect(tester.widget<TextField>(draft).controller!.text, 'Draft');
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Morado'))
            .selected,
        isTrue,
      );
      expect(store.entries.single.color, 1);
      expect(store.entries.single.note, 'Note');
      store.stale = false;
      await tap(find.widgetWithText(FilledButton, labels.retry));
      expect(store.entries.single.color, 4);
      expect(store.entries.single.note, 'Draft');
      expect(find.bySemanticsLabel('Morado'), findsOneWidget);
      await tap(find.byTooltip(labels.delete));
      expect(find.text('¿Eliminar este resaltado?'), findsOneWidget);
      await tap(find.text(labels.cancel));
      expect(store.entries, isNotEmpty);
    },
  );
}
