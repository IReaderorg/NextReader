import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';

import 'memory_notebook.dart';

void main() {
  const text = 'A🌊 tidal wave';
  late MemoryNotebook store;
  setUp(() => store = MemoryNotebook());
  Widget reader({String shown = text}) => MaterialApp(
    home: Scaffold(
      body: NotebookBody(
        notebook: store,
        bookId: 4,
        index: 2,
        text: shown,
        original: text,
      ),
    ),
  );
  Future<void> select(WidgetTester tester) async {
    tester.widget<ChapterBody>(find.byType(ChapterBody)).onAnnotate!(
      const TextRange(start: 1, end: 3),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'selecting an emoji can add a note in any of six colors and highlights the original',
    (tester) async {
      await tester.pumpWidget(reader());
      await tester.pumpAndSettle();
      await select(tester);
      expect(find.byType(ChoiceChip), findsNWidgets(6));
      await tester.tap(find.byType(ChoiceChip).at(4));
      await tester.enterText(find.byType(TextField), 'My note');
      await tester.ensureVisible(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final note = store.entries.single;
      expect(note.quote, '🌊');
      expect(note.start, 1);
      expect(note.end, 3);
      expect(note.color, 4);
      expect(note.note, 'My note');
      final spans = tester.widget<ChapterBody>(find.byType(ChapterBody)).spans!;
      expect(
        spans.singleWhere((s) => s.text == '🌊').style?.backgroundColor,
        isNotNull,
      );
    },
  );

  testWidgets('replacement text stays selectable and cannot be annotated', (
    tester,
  ) async {
    await store.annotate(4, 2, 1, 3, '🌊', 'My note', 2);
    await tester.pumpWidget(reader(shown: 'A🌊 translated version'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    expect(tester.widget<ChapterBody>(find.byType(ChapterBody)).spans, isNull);
    await select(tester);
    expect(find.textContaining('Show original'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(store.entries.length, 1);
  });
  testWidgets(
    'notes on later pages are checked before highlighting a large chapter',
    (tester) async {
      for (var i = 0; i < 250; i++) {
        await store.annotate(4, 2, 0, 1, 'X', 'Stale', 0);
      }
      await store.annotate(4, 2, 1, 3, '🌊', 'Matched', 1);
      await tester.pumpWidget(reader());
      await tester.pumpAndSettle();
      final spans = tester.widget<ChapterBody>(find.byType(ChapterBody)).spans!;
      expect(
        spans.where((s) => s.style?.backgroundColor != null).single.text,
        '🌊',
      );
    },
  );

  testWidgets('scaled RTL note editor remains usable on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
        home: Scaffold(
          body: NotebookBody(
            notebook: store,
            bookId: 4,
            index: 2,
            text: text,
            original: text,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await select(tester);
    await tester.dragUntilVisible(
      find.text('Save'),
      find.byType(ListView).last,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(store.entries.single.quote, '🌊');
  });
}
