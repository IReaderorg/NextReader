import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_page.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'fixtures.dart';

class _Library extends ChapterLibrary {
  Completer<void>? wait;
  final requests = <List<int>>[];
  bool failLookup = false;

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    requests.add(ids);
    await wait?.future;
    if (failLookup) throw StateError('private');
    return super.shelfPage(ids);
  }
}

Future<_Library> _setup(WidgetTester tester, {bool details = true}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(const Size(480, 1100));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final library = _Library();
  await library.saveBook('River', 'Author', [
    (title: 'Same', text: 'First'),
    (title: 'Same', text: 'Second'),
    (title: 'Same', text: 'Third'),
  ]);
  await library.position(1, 0, .37);
  await tester.pumpWidget(NextReader(library: library));
  await tester.pumpAndSettle();
  if (details) await press(tester, find.text('River').first);
  library.requests.clear();
  await library.position(1, 1, .61);
  return library;
}

void main() {
  testWidgets('an older lookup cannot open after a newer shelf action', (
    tester,
  ) async {
    final library = await _setup(tester, details: false);
    final first = library.wait = Completer<void>();
    await tester.tap(find.byIcon(Icons.import_contacts_rounded));
    await tester.pump();
    expect(library.requests, [
      [1],
    ]);
    library.wait = null;
    await press(tester, find.text('River'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    first.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(BookPage), findsNothing);
  });

  testWidgets('the same chapter takes its newest fraction on Resume', (
    tester,
  ) async {
    final library = await _setup(tester);
    await library.position(1, 0, .78);
    await press(tester, find.byType(FloatingActionButton));
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.start, 0);
    expect(reader.book.progress, .78);
  });

  for (final (label, action) in <(String, Finder Function())>[
    ('detail button', () => find.text('Continue Reading')),
    ('floating button', () => find.byType(FloatingActionButton)),
    ('shelf shortcut', () => find.byIcon(Icons.import_contacts_rounded)),
  ]) {
    testWidgets('$label resumes the position saved by another window', (
      tester,
    ) async {
      final library = await _setup(tester, details: label != 'shelf shortcut');
      if (label == 'detail button') {
        final page = tester.widget<BookPage>(find.byType(BookPage));
        await page.settings.update(novelInfoFab: false);
        await tester.pumpAndSettle();
        expect(find.byType(FloatingActionButton), findsNothing);
      }
      await press(tester, action());
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.start, 1);
      expect(reader.book.progress, .61);
      expect(library.requests, [
        [1],
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a late resume cannot open the reader after Back', (
    tester,
  ) async {
    final library = await _setup(tester);
    final wait = library.wait = Completer<void>();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(library.requests, [
      [1],
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    wait.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.byType(BookPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retry after a failed resume uses the latest saved chapter', (
    tester,
  ) async {
    final library = await _setup(tester);
    final label = tester.element(find.byType(BookPage)).l10n.shelfLoadFailed;
    library.failLookup = true;
    await press(tester, find.byType(FloatingActionButton));
    expect(find.byType(ReaderPage), findsNothing);
    expect(find.text(label), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    library.failLookup = false;
    await press(tester, find.byType(FloatingActionButton));
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).start, 1);
  });

  testWidgets('choosing a named chapter still respects the explicit row', (
    tester,
  ) async {
    await _setup(tester);
    await press(tester, find.text('Same').first);
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).start, 0);
  });
}
