import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/library/domain/notebook.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/reader/presentation/notebook/notebook.dart';
import 'package:omnira/features/reader/presentation/reader_chapter.dart';
import 'package:omnira/features/reader/presentation/reader_navigation.dart';
import 'package:omnira/settings.dart';

import '../notebook/memory_notebook.dart';

class _Offline extends MemoryNotebook {
  int attempts = 0;
  @override
  Future<List<Note>> notes(
    int bookId, {
    int? index,
    int offset = 0,
    int limit = 100,
  }) async {
    attempts++;
    throw StateError('unavailable');
  }
}

void main() {
  testWidgets(
    'a nested reader action consumes only its own tap and retains keyboard activation',
    (tester) async {
      final actions = <ReadingAction>[];
      final notebook = _Offline();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderTouchSurface(
              options: const ReaderOptions(mode: ReadingMode.paged),
              onAction: actions.add,
              child: Center(
                child: NotebookBody(
                  notebook: notebook,
                  bookId: 1,
                  index: 0,
                  text: 'Sea',
                  original: 'Sea',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(notebook.attempts, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(notebook.attempts, 2);
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle();
      expect(notebook.attempts, 3);
      expect(actions, isEmpty);

      final surface = tester.getRect(find.byType(ReaderTouchSurface));
      final background = surface.bottomCenter - const Offset(0, 40);
      await tester.longPressAt(background);
      await tester.tapAt(background);
      await tester.tapAt(surface.topRight + const Offset(-20, 20));
      await tester.tapAt(surface.centerLeft + const Offset(20, 0));
      expect(actions, [
        ReadingAction.controls,
        ReadingAction.forward,
        ReadingAction.backward,
      ]);
    },
  );

  testWidgets(
    'a page tap yields the exact source UTF-16 offset, while long press still selects',
    (tester) async {
      final tapped = <int>[];
      const chapter = 'Before.\nA🌊 test paragraph.\nAnd another.';
      final page = ChapterBody(
        text: chapter,
        onTapOffset: tapped.add,
      ).window(const TextRange(start: 8, end: 27));
      await tester.pumpWidget(
        ReadingScope(
          preferences: ReadingPreferences(null),
          child: MaterialApp(home: Scaffold(body: page)),
        ),
      );
      await tester.pumpAndSettle();
      final field = tester.state<EditableTextState>(find.byType(EditableText));
      final render = field.renderEditable;
      // Four display spaces precede the six source code units after the window start.
      final cursor = render.getLocalRectForCaret(
        const TextPosition(offset: 10),
      );
      final point = render.localToGlobal(cursor.center);
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(tapped, [14]);
      await tester.longPressAt(point);
      await tester.pumpAndSettle();
      expect(tapped, [14]);
      expect(find.text('Copy'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reader chapter title uses the selected prose font family', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    await settings.update(serif: true);
    final serifFamily = settings.prose.fontFamily;
    expect(serifFamily, isNotNull);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReaderChapter(
              title: 'Chapter One',
              index: 0,
              count: 2,
              active: true,
              settings: settings,
              onAction: (_) {},
              child: const Text('Body'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titleWidget = tester.widget<Text>(find.text('Chapter One'));
    expect(titleWidget.style?.fontFamily, serifFamily);
    expect(
      titleWidget.style?.fontFamilyFallback,
      settings.prose.fontFamilyFallback,
    );

    await settings.update(serif: false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderChapterEnd(
            complete: false,
            title: 'Chapter One',
            fontFamily: serifFamily,
            onPressed: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.text('Chapter One')).style?.fontFamily,
      serifFamily,
    );
  });
}
