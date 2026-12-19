import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';

import 'fixtures.dart';

class _ScopedLibrary extends ChapterLibrary {
  final List<List<int>> requested = [];
  int fullReads = 0;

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
