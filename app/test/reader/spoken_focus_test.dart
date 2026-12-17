import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';
import 'package:nextreader/preview.dart';

void main() {
  testWidgets(
    'narration follows a passage across pages and restores the search and note on stop',
    (tester) async {
      final text =
          'Search here. Saved words.\n${'A line between the passages.\n' * 85}Spoken paragraph.';
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('Test', 'Author', [
        (title: 'Dawn', text: text),
      ]);
      await library.annotate(book.id, 0, 13, 18, 'Saved', 'My note', 2);
      final target = NotebookTarget.search(book.id, (
        index: 0,
        title: 'Dawn',
        start: 0,
        end: 6,
        excerpt: 'Search here.',
      ), 'Search');
      final spoken = StreamController<TextRange?>.broadcast();
      addTearDown(spoken.close);
      final pages = <PageProgress>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotebookBody(
              notebook: library,
              bookId: book.id,
              index: 0,
              text: text,
              original: text,
              target: target,
              spoken: spoken.stream,
              compose: (content) => PagedChapter(
                content: content,
                initialFraction: 0,
                transitions: false,
                onProgress: pages.add,
                onBoundary: (_) => fail('Narration must stay in this chapter'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      ChapterBody body() =>
          tester.widget<PagedChapter>(find.byType(PagedChapter)).content;
      const search = TextRange(start: 0, end: 6);
      expect(body().focus, search);
      expect(pages.last.page, 0);
      expect(spoken.hasListener, isTrue);
      final paragraph = TextRange(
        start: text.indexOf('Spoken'),
        end: text.length,
      );
      spoken.add(paragraph);
      await tester.pumpAndSettle();
      expect(body().focus, paragraph);
      expect(find.textContaining('Spoken paragraph.'), findsOneWidget);
      expect(pages.last.page, pages.last.count - 1);
      final updates = pages.length;
      spoken.add(paragraph);
      await tester.pumpAndSettle();
      expect(pages.length, updates);
      spoken.add(null);
      await tester.pumpAndSettle();
      expect(body().focus, search);
      expect(pages.last.page, 0);
      expect(
        body().spans!
            .firstWhere((e) => e.text == 'Saved')
            .style
            ?.backgroundColor,
        isNotNull,
      );
      expect((await library.notes(book.id)).single.note, 'My note');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(spoken.hasListener, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'transformed chapters reject split characters and release stale focus',
    (tester) async {
      final library = PreviewLibrary(empty: true);
      final first = StreamController<TextRange?>.broadcast();
      final second = StreamController<TextRange?>.broadcast();
      addTearDown(first.close);
      addTearDown(second.close);
      Future<void> show(
        String text,
        StreamController<TextRange?> speech,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: NotebookBody(
                notebook: library,
                bookId: 4,
                index: 0,
                original: 'Original words',
                text: text,
                spoken: speech.stream,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      ChapterBody body() =>
          tester.widget<ChapterBody>(find.byType(ChapterBody));
      await show('👋 The translated text', first);
      first.add(const TextRange(start: 0, end: 1));
      await tester.pumpAndSettle();
      expect(body().focus, isNull);
      first.add(const TextRange(start: 3, end: 6));
      await tester.pumpAndSettle();
      expect(body().focus, const TextRange(start: 3, end: 6));
      await show('Replacement', second);
      expect(first.hasListener, isFalse);
      expect(body().focus, isNull);
      first.add(const TextRange(start: 0, end: 1));
      second.add(const TextRange(start: 0, end: 11));
      await tester.pumpAndSettle();
      expect(body().focus, const TextRange(start: 0, end: 11));
      second.addError(StateError('Disconnected'));
      await tester.pumpAndSettle();
      expect(body().focus, isNull);
      expect(body().spans, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
