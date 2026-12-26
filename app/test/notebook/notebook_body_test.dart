import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/notebook.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/settings.dart';

import 'memory_notebook.dart';

void main() {
  const text = 'A🌊 tidal wave';
  late MemoryNotebook store;
  setUp(() => store = MemoryNotebook());
  Widget reader({String shown = text, Stream<TextRange?>? spoken}) =>
      MaterialApp(
        home: Scaffold(
          body: NotebookBody(
            notebook: store,
            bookId: 4,
            index: 2,
            text: shown,
            original: text,
            spoken: spoken,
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
    'idle speech and empty notes do not rebuild or move a saved chapter',
    (tester) async {
      final notebook = _DelayedNotebook();
      final speech = StreamController<TextRange?>.broadcast();
      final settings = ReadingPreferences(null);
      final scroll = ScrollController();
      addTearDown(speech.close);
      addTearDown(settings.dispose);
      addTearDown(scroll.dispose);
      final chapter = List.generate(
        420,
        (i) => '$i. A boat crosses the river before dawn.',
      ).join('\n');
      var builds = 0;
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                controller: scroll,
                child: NotebookBody(
                  notebook: notebook,
                  bookId: 4,
                  index: 2,
                  text: chapter,
                  original: chapter,
                  spoken: speech.stream,
                  compose: (content) {
                    builds++;
                    return content;
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(notebook.reads, 1);
      expect(speech.hasListener, isTrue);
      final extent = scroll.position.maxScrollExtent;
      expect(extent, greaterThan(0));
      scroll.jumpTo(.67 * extent);
      await tester.pumpAndSettle();
      final visible = tester.widget<ChapterBody>(find.byType(ChapterBody));
      final before = builds;
      expect(before, greaterThan(0));
      // Deliver each completion in its own frame to expose both rebuilds.
      speech.add(null);
      await tester.pumpAndSettle();
      final idle = builds;
      notebook.ready.complete();
      await tester.pumpAndSettle();
      expect([idle - before, builds - idle], [0, 0]);
      expect(
        tester.widget<ChapterBody>(find.byType(ChapterBody)),
        same(visible),
      );
      expect(scroll.position.maxScrollExtent, extent);
      expect(scroll.offset, closeTo(.67 * extent, .01));
      await tester.pumpWidget(const SizedBox());
      expect(speech.hasListener, isFalse);
    },
    semanticsEnabled: false,
  );

  testWidgets('a delayed note retains the active spoken range until stop', (
    tester,
  ) async {
    final notebook = _DelayedNotebook();
    store = notebook;
    await store.annotate(4, 2, 1, 3, '🌊', 'Wave', 0);
    final speech = StreamController<TextRange?>.broadcast();
    addTearDown(speech.close);
    await tester.pumpWidget(reader(spoken: speech.stream));
    await tester.pumpAndSettle();
    ChapterBody body() => tester.widget<ChapterBody>(find.byType(ChapterBody));
    const spoken = TextRange(start: 4, end: 9);
    speech.add(spoken);
    await tester.pumpAndSettle();
    expect(body().focus, spoken);
    notebook.ready.complete();
    await tester.pumpAndSettle();
    expect(body().focus, spoken);
    Color? wave() =>
        body().spans!.singleWhere((s) => s.text == '🌊').style?.backgroundColor;
    final color = wave();
    expect(color, isNotNull);
    speech.add(null);
    await tester.pumpAndSettle();
    expect(body().focus, isNull);
    expect(wave(), color);
    expect(body().text, text);
  });

  testWidgets('an empty result after a failed note load clears retry', (
    tester,
  ) async {
    final notebook = _DelayedNotebook()..fail = true;
    store = notebook;
    await tester.pumpWidget(reader());
    notebook.ready.complete();
    await tester.pumpAndSettle();
    final retry = find.byIcon(Icons.refresh_rounded);
    expect(retry, findsOneWidget);
    notebook.fail = false;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(notebook.reads, 2);
    expect(retry, findsNothing);
    expect(find.byType(ChapterBody), findsOneWidget);
  });

  testWidgets(
    'selecting an emoji can add a note in any of six colors and highlights the original',
    (tester) async {
      await tester.pumpWidget(reader());
      await tester.pumpAndSettle();
      await select(tester);
      expect(find.byType(ChoiceChip), findsNWidgets(6));
      await tester.tap(find.byType(ChoiceChip).at(4));
      await tester.enterText(
        find.byKey(const ValueKey('notebook-draft')),
        'My note',
      );
      await tester.pumpAndSettle();
      expect(find.text('Save'), findsOneWidget);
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
    final highlight = find.widgetWithText(FilledButton, 'Highlight');
    await tester.dragUntilVisible(
      highlight,
      find.byType(ListView).last,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    await tester.tap(highlight);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(store.entries.single.quote, '🌊');
  });
}

class _DelayedNotebook extends MemoryNotebook {
  final ready = Completer<void>();
  int reads = 0;
  bool fail = false;

  @override
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  }) async {
    reads++;
    await ready.future;
    if (fail) throw StateError('unavailable');
    return super.notes(bookId, index: index, offset: offset, limit: limit);
  }
}
