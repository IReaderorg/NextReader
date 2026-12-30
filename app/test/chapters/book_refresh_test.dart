import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'fixtures.dart';

class _ScopedLibrary extends ChapterLibrary {
  final List<List<int>> requested = [];
  int fullReads = 0;
  bool rejectFavorite = false;
  Completer<void>? pendingFavorite;

  @override
  Future<void> favorite(int id, bool value) async {
    if (rejectFavorite) throw StateError('private test failure');
    if (pendingFavorite case final gate?) await gate.future;
    await super.favorite(id, value);
  }

  @override
  Future<List<Book>> books() async {
    fullReads++;
    throw StateError('Book details must not request the entire library.');
  }

  @override
  Future<List<Book>> shelfPage(List<int> ids) {
    requested.add(ids);
    return super.shelfPage(ids);
  }
}

void main() {
  testWidgets('a failed favorite stays unselected and can be retried', (
    tester,
  ) async {
    final library = _ScopedLibrary()..rejectFavorite = true;
    final book = await library.saveBook('A title', 'Author', [
      (title: 'Chapter', text: 'Body'),
    ]);
    await openBook(tester, library, book, size: const Size(360, 780));
    final s = tester.element(find.byType(BookHeader)).l10n;
    await press(tester, find.byTooltip(s.bookFavorite));
    expect(find.text(s.shelfUpdateFailed), findsOneWidget);
    expect(find.textContaining('private test failure'), findsNothing);
    expect(find.byTooltip(s.bookUnfavorite), findsNothing);
    library.rejectFavorite = false;
    await press(tester, find.byTooltip(s.bookFavorite));
    expect(find.byTooltip(s.bookUnfavorite), findsOneWidget);
    expect(library.fullReads, 0);
  });

  testWidgets('phone heart toggles a favorite without removing the book', (
    tester,
  ) async {
    final library = ChapterLibrary();
    final book = await library.saveBook('A title', 'Author', [
      (title: 'Chapter', text: 'Body'),
    ]);
    await openBook(tester, library, book, size: const Size(360, 780));
    final s = tester.element(find.byType(BookHeader)).l10n;
    await press(tester, find.byTooltip(s.bookFavorite));
    expect((await library.books()).single.favorite, isTrue);
    await press(tester, find.byTooltip(s.bookUnfavorite));
    expect((await library.books()).single.favorite, isFalse);
    await press(tester, find.text(s.bookRemove));
    expect(find.text(s.bookRemoveBody(book.title)), findsOneWidget);
    await press(tester, find.text(s.cancel));
    expect((await library.books()).single.id, book.id);
    expect(find.byTooltip(s.bookFavorite), findsOneWidget);
  });

  testWidgets(
    'returning to compact details reflects a covered favorite write',
    (tester) async {
      final gate = Completer<void>();
      final library = _ScopedLibrary()..pendingFavorite = gate;
      final book = await library.saveBook('Open book', 'Author', [
        (title: 'Intro', text: 'One'),
      ]);
      await openBook(
        tester,
        library,
        book,
        size: const Size(320, 800),
        scale: 1.4,
      );
      final context = tester.element(find.byType(BookHeader));
      final s = context.l10n;
      final navigator = Navigator.of(context);
      await press(tester, find.byTooltip(s.bookActions));
      await press(tester, find.text(s.bookFavorite));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Covering route')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Covering route'), findsOneWidget);
      expect(library.requested, isEmpty);
      navigator.pop();
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip(s.bookActions));
      expect(find.text(s.bookUnfavorite), findsOneWidget);
      expect(library.requested, [
        [book.id],
      ]);
      expect(library.fullReads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('changing a favorite refreshes only the open book', (
    tester,
  ) async {
    final library = _ScopedLibrary();
    await library.saveBook('Another book', 'Author', [
      (title: 'Intro', text: 'One'),
    ]);
    final book = await library.saveBook('Open book', 'Author', [
      (title: 'Intro', text: 'Two'),
    ]);
    await openBook(tester, library, book);
    await press(tester, find.byTooltip('Add to favorites'));

    expect(library.fullReads, 0);
    expect(library.requested, [
      [book.id],
    ]);
    expect(find.byTooltip('Remove favorite'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
