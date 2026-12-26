import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/notebook.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'memory_notebook.dart';

void main() {
  final draft = find.byKey(const ValueKey('notebook-draft'));
  late MemoryNotebook store;
  NotebookTarget? selected;
  setUp(() {
    store = MemoryNotebook();
    selected = null;
  });
  Widget app({bool search = false, int? index}) => MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => FilledButton(
          onPressed: () async {
            selected = await showNotebook(
              context,
              notebook: store,
              bookId: 4,
              index: index,
              search: search,
            );
          },
          child: const Text('Open'),
        ),
      ),
    ),
  );
  Future<void> tap(WidgetTester tester, String text) async {
    final item = find.text(text).last;
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'empty search pages advance to the next cursor and preserve the exact hit',
    (tester) async {
      const cursor = (chapter: 257, offset: 0);
      const hit = (
        index: 277,
        title: 'Waves',
        start: 2,
        end: 6,
        excerpt: 'A TIDE rises',
      );
      store.pages.addAll([
        (hits: <TextHit>[], next: cursor),
        (hits: [hit], next: null),
      ]);
      await tester.pumpWidget(app(search: true));
      await tap(tester, 'Open');
      await tester.enterText(find.byType(TextField), 'tide');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(store.searches.last.from, cursor);
      await tap(tester, 'A TIDE rises');
      expect(selected?.index, 277);
      expect(
        selected?.resolve(hit.excerpt, bookId: 4, index: 277),
        const TextRange(start: 2, end: 6),
      );
    },
  );

  testWidgets(
    'a chapter-only query never broadens its scope when advancing pages',
    (tester) async {
      const first = (
        index: 3,
        title: 'Waves',
        start: 2,
        end: 6,
        excerpt: 'A tide rises',
      );
      const cursor = (chapter: 3, offset: 8);
      store.pages.addAll([
        (hits: [first], next: cursor),
        (hits: [first], next: null),
      ]);
      await tester.pumpWidget(app(search: true, index: 3));
      await tap(tester, 'Open');
      await tester.enterText(find.byType(TextField), 'tide');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(TextField)).l10n;
      expect(find.text(s.readingFlowScanFrom(4)), findsOneWidget);
      await tap(tester, s.readingFlowContinueSearch);
      expect(store.searches.length, 2);
      expect(store.searches.last.from, cursor);
      expect(store.searches.every((s) => s.index == 3), isTrue);
    },
  );

  testWidgets(
    'editing saves the new revision and deleting needs confirmation',
    (tester) async {
      await store.annotate(4, 2, 1, 3, '🌊', 'Note', 1);
      await tester.pumpWidget(app());
      await tap(tester, 'Open');
      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(draft).controller!.text, 'Note');
      await tester.enterText(draft, 'Updated');
      await tap(tester, 'Save');
      expect(store.entries.single.revision, 2);
      expect(find.text('Updated'), findsOneWidget);
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      expect(store.entries, isNotEmpty);
      await tap(tester, 'Delete');
      expect(store.entries, isEmpty);
    },
  );

  testWidgets(
    'stale saves keep the draft and stale deletes preserve the note',
    (tester) async {
      await store.annotate(4, 2, 1, 3, '🌊', 'Note', 1);
      store.stale = true;
      await tester.pumpWidget(app());
      await tap(tester, 'Open');
      await tester.tap(find.byTooltip('Edit'));
      await tester.pumpAndSettle();
      final s = tester.element(draft).l10n;
      await tester.enterText(draft, 'Draft');
      await tap(tester, 'Save');
      expect(find.textContaining('note may have changed'), findsOneWidget);
      expect(find.text('Draft'), findsOneWidget);
      expect(find.textContaining('private diagnostic'), findsNothing);
      expect(store.entries.single.note, 'Note');
      await tap(tester, s.cancel);
      expect(find.text(s.providerDiscard), findsOneWidget);
      await tap(tester, s.readerLeaveUnsaved);
      expect(draft, findsNothing);
      expect(store.entries.single.revision, 1);
      await tester.tap(find.byTooltip('Delete'));
      await tester.pumpAndSettle();
      await tap(tester, 'Delete');
      expect(store.entries.length, 1);
      expect(find.textContaining('could not be deleted'), findsOneWidget);
    },
  );
  testWidgets(
    'a long empty scan pauses and can resume from the next exact cursor',
    (tester) async {
      for (var n = 1; n <= 8; n++) {
        store.pages.add((
          hits: <TextHit>[],
          next: (chapter: n * 256, offset: 0),
        ));
      }
      store.pages.add((
        hits: [(index: 2050, title: 'Sea', start: 0, end: 4, excerpt: 'Tide')],
        next: null,
      ));
      await tester.pumpWidget(app(search: true));
      await tap(tester, 'Open');
      await tester.enterText(find.byType(TextField), 'Tide');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(store.searches.length, 8);
      final s = tester.element(find.byType(TextField)).l10n;
      expect(find.text(s.readingFlowScanFrom(2049)), findsOneWidget);
      await tap(tester, s.readingFlowContinueSearch);
      expect(store.searches.length, 9);
      expect(store.searches.every((request) => request.index == null), isTrue);
      expect(store.searches.last.from, (chapter: 2048, offset: 0));
      await tap(tester, 'Tide');
      expect(selected?.index, 2050);
    },
  );

  testWidgets(
    'detached notes can be managed but never jump to a stale passage',
    (tester) async {
      store.entries.add((
        id: 10,
        bookId: 4,
        index: 2,
        start: 0,
        end: 4,
        quote: 'Tide',
        note: 'Private',
        color: 0,
        revision: 1,
        updatedAt: 1.0,
        status: 'Detached',
      ));
      await tester.pumpWidget(app());
      await tap(tester, 'Open');
      await tap(tester, 'Tide');
      expect(selected, isNull);
      expect(find.textContaining('no longer attached'), findsOneWidget);
      expect(find.byTooltip('Edit'), findsOneWidget);
    },
  );
}
