import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/preview.dart';

import 'reader/reader_controls.dart';

void main() {
  testWidgets(
    'book search opens a verified passage and reader notes reopen the original selection',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(340, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Island', 'Test', [
        (title: 'Dawn', text: 'The sky brightens.'),
        (title: 'Shore', text: 'Light over blue water.'),
      ]);
      await library.annotate(book.id, 1, 11, 15, 'blue', 'A color', 2);
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text(book.title).first);
      await tap(find.byTooltip('Book actions'));
      await tap(find.text('Search in book'));
      await tester.enterText(find.byType(TextField).last, 'water');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tap(find.text('Shore').last);
      expect(find.byType(NotebookBody), findsOneWidget);
      NotebookBody body() =>
          tester.widget<NotebookBody>(find.byType(NotebookBody));
      expect(body().index, 1);
      expect(body().target?.start, 16);
      expect(body().target?.end, 21);
      expect(body().text, body().original);
      await openReaderOverflow(tester);
      await tapReaderAction(tester, 'Notes');
      expect(find.text('This chapter'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'This chapter'))
            .selected,
        isTrue,
      );
      await tap(find.text('A color'));
      expect(body().target?.start, 11);
      expect(body().target?.end, 15);
      expect(tester.takeException(), isNull);
    },
  );
}
