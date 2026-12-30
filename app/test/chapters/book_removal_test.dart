import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

class _Library extends ChapterLibrary implements ReviewedChapters {
  final store = ReviewedQueueProbe();
  final catalog = TestCatalog();
  late final service = SourceLibrary(
    this,
    SourceRegistry(Store()),
    catalog,
    store,
  );
  late final Book target;
  final reviews = <int>[];
  final attempts = <int>[];
  Completer<void>? release;
  String? replacementTitle;
  String readRevision = 'read-1';

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    if (replacementTitle case final title?) {
      return [
        Book(
          id: target.id,
          title: title,
          author: target.author,
          count: target.count,
        ),
      ];
    }
    return super.shelfPage(ids);
  }

  @override
  Future<Future<void> Function()> reviewRemoval(int id) async {
    reviews.add(id);
    final reviewed = (await notes(id)).single;
    return () async {
      attempts.add(id);
      if (release case final gate?) await gate.future;
      if ((await notes(id)).single != reviewed) throw BookRemovalIssue.changed;
      // The engine commits job cancellation together with book removal.
      await super.remove(id);
      store.response = DownloadSnapshot(
        revision: store.response.revision + 1,
        jobs: store.response.jobs.where((job) => job.bookId != id).toList(),
      );
    };
  }

  @override
  Future<void> remove(int id) => fail('Unreviewed book removal');

  @override
  Future<ChapterCatalog> chapterCatalog(
    int bookId, {
    bool Function()? current,
  }) async => (
    rows: await contents(bookId),
    readRevision: readRevision,
    bookmarkRevision: 'marks-1',
  );

  @override
  Future<ChapterFlagChange> changeChapterFlags(
    int bookId,
    List<int> indices, {
    required bool bookmark,
    required bool value,
    required String revision,
  }) => fail('Removal must not rewrite chapter flags');

  Future<AppStrings> open(WidgetTester tester, {bool stacked = false}) async {
    final id = (await linkSource('shelf', catalog.current)).id;
    await storeLinked(id, 0, 0, catalog.chapters.first.url, 'Keep this copy');
    await position(id, 0, 0.5);
    await bookmark(id, 0, true);
    await annotate(id, 0, 0, 4, 'Keep', 'Original note', 0);
    target = (await books()).single;
    store.response = DownloadSnapshot(
      revision: 5,
      jobs: [
        DownloadJob(
          bookId: id,
          title: target.title,
          total: 2,
          completed: 1,
          state: DownloadState.paused,
        ),
      ],
    );
    final first = stacked
        ? await saveBook('Earlier book', 'Author', [
            (title: 'Opening', text: 'Still here'),
          ])
        : target;
    await openBook(tester, this, first, service: service);
    final page = find.byType(BookPage);
    if (stacked) {
      final settings = tester.widget<BookPage>(page).settings;
      unawaited(
        Navigator.of(tester.element(page)).push<void>(
          MaterialPageRoute(
            builder: (_) =>
                BookPage(book: target, library: this, settings: settings),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }
    expect(service.queue.jobs.single.bookId, id);
    return tester.element(page).l10n;
  }

  Future<void> expectIntact(String note) async {
    final id = target.id;
    final saved = (await books()).single;
    expect(saved.id, id);
    expect(saved.progress, 0.5);
    expect((await notes(id)).single.note, note);
    expect((await contents(id)).first.bookmarked, isTrue);
    expect((await read(id, 0)).text, 'Keep this copy');
    expect(service.queue.revision, 5);
    expect(service.queue.jobs.single.bookId, id);
    expect(store.actions, isEmpty);
    expect(store.excludes, isEmpty);
  }
}

Future<void> _prompt(WidgetTester tester, AppStrings s, Book book) async {
  await press(tester, find.byTooltip(s.bookActions));
  await press(tester, find.widgetWithText(ListTile, s.bookRemove));
  expect(find.text(s.bookRemoveTitle), findsOneWidget);
  final disclosure = s.bookRemoveBody(book.title);
  expect(find.text(disclosure), findsOneWidget);
  expect(disclosure, contains(book.title));
  expect(disclosure, contains('offline chapters, progress, bookmarks, notes'));
  expect(
    disclosure,
    contains(
      'highlights, reading rules, provider links and saved translations',
    ),
  );
  expect(disclosure, contains('cancels its downloads and translation jobs'));
  expect(disclosure, contains('original file stays on your device'));
  expect(find.text(s.transferRetain(1)), findsNothing);
}

void main() {
  testWidgets('a new favorite must be shown before confirming removal', (
    tester,
  ) async {
    final library = _Library();
    final s = await library.open(tester);
    await library.favorite(library.target.id, true);
    await press(tester, find.byTooltip(s.bookActions));
    await press(tester, find.widgetWithText(ListTile, s.bookRemove));
    expect(find.text(s.bookRemoveTitle), findsNothing);
    expect(find.text(s.bookRemoveChanged), findsOneWidget);
    expect(library.attempts, isEmpty);
    expect((await library.books()).single.favorite, isTrue);
    await library.expectIntact('Original note');
  });

  for (final titleChanged in [true, false]) {
    testWidgets(
      'discard a stale book before removing (renamed: $titleChanged)',
      (tester) async {
        final library = _Library();
        final s = await library.open(tester);
        if (titleChanged) {
          library.replacementTitle = 'New edition';
        } else {
          library.readRevision = 'read-2';
        }
        await press(tester, find.byTooltip(s.bookActions));
        await press(tester, find.widgetWithText(ListTile, s.bookRemove));
        expect(find.text(s.bookRemoveTitle), findsNothing);
        expect(find.text(s.bookRemoveChanged), findsOneWidget);
        expect(library.attempts, isEmpty);
        await library.expectIntact('Original note');
      },
    );
  }

  testWidgets('cancelling book removal keeps notes and paused work', (
    tester,
  ) async {
    final library = _Library();
    final s = await library.open(tester);
    await _prompt(tester, s, library.target);
    expect(library.reviews, [library.target.id]);
    expect(library.attempts, isEmpty);
    await press(tester, find.widgetWithText(TextButton, s.cancel));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(BookPage), findsOneWidget);
    expect(library.attempts, isEmpty);
    await library.expectIntact('Original note');
  });

  testWidgets('a note edited during confirmation invalidates book removal', (
    tester,
  ) async {
    final library = _Library();
    final s = await library.open(tester);
    final id = library.target.id;
    await _prompt(tester, s, library.target);
    expect(library.reviews, [id]);
    final note = (await library.notes(id)).single;
    await library.editNote(note, 'New note', note.color);
    await press(tester, find.widgetWithText(FilledButton, s.remove));
    expect(library.attempts, [id]);
    expect(library.reviews, [id]);
    expect(find.text(s.bookRemoveChanged), findsOneWidget);
    expect(find.byType(BookPage), findsOneWidget);
    await library.expectIntact('New note');
  });

  for (final covered in [false, true]) {
    testWidgets('book removal closes only its own route (covered: $covered)', (
      tester,
    ) async {
      final gate = Completer<void>();
      final library = _Library()..release = gate;
      final s = await library.open(tester, stacked: true);
      final id = library.target.id;
      final navigator = Navigator.of(tester.element(find.byType(BookPage)));
      await _prompt(tester, s, library.target);
      await press(tester, find.widgetWithText(FilledButton, s.remove));
      expect(library.attempts, [id]);
      expect(library.store.actions, isEmpty);
      expect(library.service.queue.jobs.single.bookId, id);
      if (covered) {
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(body: Text('New screen')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }
      gate.complete();
      await tester.pumpAndSettle();
      expect(library.reviews, [id]);
      expect((await library.books()).single.title, 'Earlier book');
      expect(await library.notes(id), isEmpty);
      expect(library.service.queue.jobs, isEmpty);
      expect(library.service.queue.revision, 6);
      expect(library.store.actions, isEmpty);
      expect(library.store.excludes, isEmpty);
      expect(find.text(s.shelfRefreshBookFailed), findsNothing);
      if (covered) {
        expect(find.text('New screen'), findsOneWidget);
        navigator.pop();
        await tester.pumpAndSettle();
      }
      expect(
        tester.widget<BookPage>(find.byType(BookPage)).book.title,
        'Earlier book',
      );
      expect(navigator.canPop(), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('stale selection reloads before a new removal review', (
    tester,
  ) async {
    final library = _Library();
    final s = await library.open(tester);
    final store = library.store;
    final remove = find.byTooltip(s.deleteContent);
    final row = find.ancestor(of: remove, matching: find.byType(ListTile));
    await press(tester, row, hold: true);
    expect(find.byTooltip(s.deselectAll), findsOneWidget);
    await press(tester, remove);
    expect(store.previews.single.$1, library.target.id);
    expect(store.previews.single.$2, [0]);
    expect(store.previews.single.$3, 'read-1');
    library.readRevision = 'read-2';
    store.stale = true;
    await press(tester, find.widgetWithText(FilledButton, s.remove));
    expect(find.text(s.downloadChanged), findsOneWidget);
    expect(find.text(s.retry), findsNothing);
    expect(store.evictions, hasLength(1));
    await library.expectIntact('Original note');

    // The floating warning can cover the restored row's delete button.
    final warning = find.widgetWithText(SnackBar, s.downloadChanged);
    await tester.drag(warning, Offset(0, tester.getSize(warning).height));
    await tester.pumpAndSettle();
    expect(warning, findsNothing);
    expect(find.byTooltip(s.deselectAll), findsNothing);
    expect(row, findsOneWidget);
    store.stale = false;
    await press(tester, remove);
    expect(find.text(s.transferRetain(1)), findsOneWidget);
    expect(store.previews, hasLength(2));
    expect(store.previews.last.$1, library.target.id);
    expect(store.previews.last.$2, [0]);
    expect(store.previews.last.$3, 'read-2');
    await press(tester, find.widgetWithText(TextButton, s.cancel));
    expect(store.evictions, hasLength(1));
    await library.expectIntact('Original note');
  });

  testWidgets('chapter removal reviews one copy and rejects a stale job', (
    tester,
  ) async {
    final library = _Library();
    final s = await library.open(tester);
    final store = library.store;
    final id = library.target.id;
    final remove = find.byTooltip(s.deleteContent);
    await press(tester, remove);
    expect(find.text(s.transferRetain(1)), findsOneWidget);
    expect(
      s.transferRetain(1),
      contains('Bookmarks and reading progress stay'),
    );
    expect(find.text(s.bookRemoveTitle), findsNothing);
    expect(store.previews.single.$1, id);
    expect(store.previews.single.$2, [0]);
    expect(store.previews.single.$3, 'read-1');
    await press(tester, find.widgetWithText(TextButton, s.cancel));
    expect(store.evictions, isEmpty);
    await press(tester, remove);
    expect(store.previews, hasLength(2));
    store.stale = true;
    await press(tester, find.widgetWithText(FilledButton, s.remove));
    expect(store.evictions.single.$1, id);
    expect(store.evictions.single.$2, [0]);
    expect(store.evictions.single.$3, 'approved');
    expect(library.reviews, isEmpty);
    expect(find.text(s.downloadChanged), findsOneWidget);
    await library.expectIntact('Original note');
  });
}
