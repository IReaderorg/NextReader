import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_options.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../downloads/source_library_test.dart' show TestCatalog;
import 'fixtures.dart';

class _ExportLibrary extends ChapterLibrary {
  EpubExportOptions? saved;

  @override
  Future<bool> export(
    Book book, {
    EpubExportOptions options = const EpubExportOptions(),
  }) async {
    saved = options;
    return true;
  }
}

void main() {
  for (final status in [null, 0, 6]) {
    testWidgets('finishing a book keeps its publication status ($status)', (
      tester,
    ) async {
      final library = ChapterLibrary();
      final catalog = TestCatalog();
      final saved = await library.linkSource('test', (
        book: catalog.book,
        summary: '',
        genres: null,
        publicationStatus: status,
        chapters: catalog.chapters,
      ));
      await library.changeChapters(saved.id, [0, 1], read: true);
      final book = Book(
        id: saved.id,
        title: saved.title,
        author: saved.author,
        count: saved.count,
        lastRead: 1,
        chapter: 1,
        progress: 1,
        publicationStatus: 4,
      );
      await openBook(
        tester,
        library,
        book,
        locale: const Locale('ar'),
        rtl: true,
        scale: 2,
        size: const Size(320, 720),
      );
      final labels = tester.element(find.byType(ChapterTools)).l10n;
      expect(
        find.text(status == 6 ? labels.hiatus : labels.finished),
        findsOneWidget,
      );
      expect(find.text(labels.completed), findsNothing);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, 1);
    });
  }

  for (final language in ['es', 'ar']) {
    testWidgets(
      'a large $language chapter hint fits without changing search input',
      (tester) async {
        final library = ChapterLibrary();
        final book = await library.saveBook('Sea', 'A', [
          (title: 'Noon', text: 'Day'),
          (title: 'Dawn', text: 'Morning'),
          // A single match opens the chapter when submitted.
          (title: 'Dawn again', text: 'Another morning'),
        ]);
        await openBook(
          tester,
          library,
          book,
          locale: Locale(language),
          rtl: language == 'ar',
          scale: 2,
          size: const Size(320, 720),
        );
        final labels = tester.element(find.byType(ChapterTools)).l10n;
        await press(tester, find.byTooltip(labels.searchChapters));
        final field = find.byType(TextField);
        void expectSearchTextFits() {
          for (final text in [
            labels.searchChapters,
            labels.bookFlowChapterSearchHint,
          ]) {
            final part = find.descendant(of: field, matching: find.text(text));
            expect(part, findsOneWidget);
            expect(
              tester.renderObject<RenderParagraph>(part).didExceedMaxLines,
              isFalse,
              reason: text,
            );
          }
        }

        expectSearchTextFits();
        expect(tester.widget<TextField>(field).maxLines, 1);
        await tester.enterText(field, 'aw');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(tester.testTextInput.isVisible, isFalse);
        expect(find.text('Noon'), findsNothing);
        await press(tester, find.byTooltip(labels.clearSearch));
        expect(tester.testTextInput.isVisible, isTrue);
        expectSearchTextFits();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a local chapter announces each status once in Spanish', (
    tester,
  ) async {
    final library = ChapterLibrary();
    final book = await library.saveBook('Northwind Log', 'A. River', [
      (title: 'Beacon', text: 'Short text.'),
    ]);
    await library.changeChapters(book.id, [0], bookmarked: true);
    await openBook(tester, library, book, locale: const Locale('es'));
    final label = tester.getSemantics(find.text('Beacon')).label;
    expect('Marcado'.allMatches(label), hasLength(1));
    expect('Sin conexión'.allMatches(label), hasLength(1));
  });

  testWidgets(
    'the Spanish book menu sends the chosen EPUB formatting to the repository',
    (tester) async {
      final library = _ExportLibrary();
      final book = await library.saveBook('Northwind Log', 'A. River', [
        (title: 'Crossing', text: 'Ferry.'),
      ]);
      await openBook(tester, library, book, locale: const Locale('es'));
      await press(tester, find.byTooltip('Acciones del libro'));
      await press(tester, find.text('Exportar ePub'));
      await press(tester, find.text('Incluir índice'));
      await press(tester, find.text('Numerar los capítulos'));
      await press(tester, find.text('Más espacio entre párrafos'));
      await press(tester, find.text('Exportar ePub').last);
      expect(library.saved?.includeCover, isFalse);
      expect(library.saved?.includeToc, isFalse);
      expect(library.saved?.numberedChapters, isTrue);
      expect(library.saved?.relaxedSpacing, isTrue);
      expect(find.text('Se exportó el EPUB (1 capítulo).'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a local book and its reader use the selected Spanish locale', (
    tester,
  ) async {
    final library = ChapterLibrary();
    final book = await library.saveBook('Northwind Log', 'A. River', [
      (title: 'Crossing', text: 'Short text.'),
      (title: 'Beacon', text: 'Two ships waited for the ferry.'),
    ]);
    await openBook(tester, library, book, locale: const Locale('es'));
    expect(find.text('Northwind Log'), findsWidgets);
    expect(find.text('Local'), findsOneWidget);
    expect(find.text('2 capítulos · Sin conexión'), findsOneWidget);
    expect(find.text('Sin seguimiento'), findsOneWidget);
    expect(find.byTooltip('Seguimiento'), findsOneWidget);
    expect(find.byTooltip('Añadir a favoritos'), findsOneWidget);
    const remove = 'Quitar de la biblioteca';
    expect(
      find.widgetWithText(RemoveFromLibraryButton, remove),
      findsOneWidget,
    );
    await press(tester, find.byTooltip('Acciones del libro'));
    expect(find.text('Buscar en el libro'), findsOneWidget);
    await press(tester, find.widgetWithText(ListTile, remove));
    expect(find.text('¿Quitar de la biblioteca?'), findsOneWidget);
    expect(find.textContaining('«Northwind Log»'), findsOneWidget);
    await press(tester, find.text('Cancelar'));
    await press(tester, find.text('Beacon'));
    expect(find.text('Terminar el libro'), findsOneWidget);
    expect(find.textContaining('Two ships'), findsWidgets);
    expect(find.text('Finish book'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'two offline chapters use Arabic dual and preserve the book title',
    (tester) async {
      final library = ChapterLibrary();
      final book = await library.saveBook('River', 'Reader', [
        (title: 'أ', text: 'أولاً'),
        (title: 'ب', text: 'ثانياً'),
      ]);
      await openBook(
        tester,
        library,
        book,
        locale: const Locale('ar'),
        rtl: true,
        scale: 1.55,
        size: const Size(340, 840),
      );
      expect(find.text('River'), findsWidgets);
      expect(find.text('فصلان · دون اتصال'), findsOneWidget);
      expect(find.text('بدء القراءة'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
