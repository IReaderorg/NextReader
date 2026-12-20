import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_view.dart';
import 'package:nextreader/features/reader/presentation/notebook/notebook.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

class _Library extends ChapterLibrary {
  Completer<void>? hold;
  Completer<void>? summary;
  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    final wait = summary;
    summary = null;
    if (wait != null) await wait.future;
    return super.shelfPage(ids);
  }

  @override
  Future<List<ChapterInfo>> contents(int id) async {
    final rows = await super.contents(id);
    final wait = hold;
    hold = null;
    if (wait != null) await wait.future;
    return rows;
  }
}

Finder _row(int index) =>
    find.byWidgetPredicate((w) => w is ChapterRow && w.index == index);
AppStrings _labels(WidgetTester tester) =>
    tester.element(find.byType(ChapterRow).first).l10n;

typedef _Details = ({
  int id,
  _Library library,
  QueueProbe store,
  SourceLibrary service,
});

DownloadSnapshot _paused(int id, int revision) => DownloadSnapshot(
  revision: revision,
  jobs: [
    DownloadJob(
      bookId: id,
      title: 'Voyage',
      total: 1,
      completed: 0,
      state: DownloadState.paused,
    ),
  ],
);

Future<void> _completeQueue(
  WidgetTester tester,
  _Details state, {
  int revision = 2,
}) async {
  state.store.response = DownloadSnapshot(revision: revision);
  await state.service.queue.load();
  await tester.pumpAndSettle();
}

Future<_Details> _details(WidgetTester tester) async {
  final library = _Library();
  final initial = await library.saveBook('Voyage', 'Reader', [
    for (var i = 0; i < 5; i++)
      (title: i.isEven ? 'Echo' : 'Other', text: 'Body $i.'),
  ]);
  final id = initial.id;
  await library.position(id, 2, .5);
  final store = QueueProbe()..response = _paused(id, 1);
  final service = SourceLibrary(
    library,
    SourceRegistry(Store()),
    TestCatalog(),
    store,
  );
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  await settings.saveChapterView(
    id,
    const ChapterView(
      filters: {ChapterFilter.unread: true},
      descending: true,
    ).encode(),
  );
  await openBook(
    tester,
    library,
    (await library.books()).single,
    settings: settings,
    service: service,
    locale: const Locale('es'),
    size: const Size(440, 1550),
  );
  await press(tester, find.byTooltip(_labels(tester).searchChapters));
  await tester.enterText(find.byType(TextField), ' Echo ');
  await tester.pumpAndSettle();
  expect(
    tester
        .widgetList<ChapterRow>(find.byType(ChapterRow))
        .map((row) => row.index),
    [4, 2, 0],
  );
  return (id: id, library: library, store: store, service: service);
}

void main() {
  testWidgets(
    'a reverse search range edits only the displayed duplicate ordinals',
    (tester) async {
      final state = await _details(tester);
      final strings = _labels(tester);
      expect(tester.widget<ChapterRow>(_row(2)).current, isTrue);
      await press(tester, _row(4), hold: true);
      await press(tester, _row(0));
      await press(tester, find.byTooltip(strings.selectBetween));
      await press(tester, find.byTooltip(strings.bookmark));
      expect(state.library.edits.single.indices, [0, 2, 4]);
      expect(state.library.edits.single.bookmarked, isTrue);
      await press(tester, _row(4));
      final body = tester.widget<NotebookBody>(find.byType(NotebookBody));
      expect(body.index, 4);
      expect(body.original, 'Body 4.');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<ChapterRow>(_row(4)).current, isTrue);
      await press(tester, find.byTooltip(strings.resume));
      expect(tester.widget<NotebookBody>(find.byType(NotebookBody)).index, 4);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a background refresh drops a hidden ordinal before the next selection action',
    (tester) async {
      final state = await _details(tester);
      final strings = _labels(tester);
      await press(tester, _row(4), hold: true);
      await press(tester, _row(2));
      await state.library.markRead(state.id, 4, true);
      await _completeQueue(tester, state);
      expect(_row(4), findsNothing);
      expect(tester.widget<ChapterRow>(_row(2)).selected, isTrue);
      await press(tester, find.byTooltip(strings.bookmark));
      expect(state.library.edits.single.indices, [2]);
      expect((await state.library.contents(state.id))[4].bookmarked, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('changes to the sort view do not expose old rows for selection', (
    tester,
  ) async {
    final state = await _details(tester);
    final wait = Completer<void>();
    state.library.hold = wait;
    final strings = _labels(tester);
    await press(tester, find.byTooltip(strings.filterAndSort));
    await press(tester, find.text(strings.sort));
    await press(tester, find.text(strings.title));
    await press(tester, find.text(strings.done));
    expect(state.library.hold, isNull);
    expect(tester.widget<ChapterRow>(_row(4)).select, isNull);
    wait.complete();
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<ChapterRow>(find.byType(ChapterRow))
          .map((row) => row.index),
      [0, 2, 4],
    );
    await press(tester, _row(2), hold: true);
    await press(tester, find.byTooltip(_labels(tester).markAsRead));
    expect(state.library.edits.single.indices, [2]);
    expect(state.library.edits.single.read, isTrue);
  });

  testWidgets(
    'a refresh disables the old selection until the book and its chapters agree',
    (tester) async {
      final state = await _details(tester);
      await press(tester, _row(4), hold: true);
      await state.library.markRead(state.id, 4, true);
      final wait = Completer<void>();
      state.library.summary = wait;
      await _completeQueue(tester, state);
      expect(state.library.summary, isNull);
      expect(
        tester.widget<ChapterActionBar>(find.byType(ChapterActionBar)).onAction,
        isNull,
      );
      wait.complete();
      await tester.pumpAndSettle();
      expect(_row(4), findsNothing);
      expect(find.byType(ChapterActionBar), findsNothing);
      expect(state.library.edits, isEmpty);
    },
  );

  testWidgets('a failed book refresh leaves the previous selection usable', (
    tester,
  ) async {
    final state = await _details(tester);
    final labels = _labels(tester);
    await press(tester, _row(2), hold: true);
    final wait = Completer<void>();
    state.library.summary = wait;
    await _completeQueue(tester, state);
    wait.completeError(StateError('Synthetic summary failure'));
    await tester.pumpAndSettle();
    expect(find.text(labels.shelfRefreshBookFailed), findsOneWidget);
    expect(tester.widget<ChapterRow>(_row(2)).selected, isTrue);
    await press(tester, find.byTooltip(labels.bookmark));
    expect(state.library.edits.single.indices, [2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'retrying failed chapter contents prunes a newly hidden chapter',
    (tester) async {
      final state = await _details(tester);
      final labels = _labels(tester);
      await press(tester, _row(4), hold: true);
      await press(tester, _row(2));
      await state.library.markRead(state.id, 4, true);
      final wait = Completer<void>();
      state.library.hold = wait;
      await _completeQueue(tester, state);
      wait.completeError(StateError('Synthetic chapter failure'));
      await tester.pumpAndSettle();
      expect(find.byType(ChapterActionBar), findsNothing);
      await press(tester, find.text(labels.retry));
      expect(_row(4), findsNothing);
      await press(tester, find.byTooltip(labels.bookmark));
      expect(state.library.edits.single.indices, [2]);
      expect(tester.takeException(), isNull);
    },
  );

  for (final back in [true, false]) {
    testWidgets(
      '${back ? "Back" : "Deselect"} can cancel selection during a delayed refresh',
      (tester) async {
        final state = await _details(tester);
        await press(tester, _row(2), hold: true);
        final wait = Completer<void>();
        state.library.hold = wait;
        await _completeQueue(tester, state);
        expect(state.library.hold, isNull);
        expect(
          tester
              .widget<IconButton>(
                find.widgetWithIcon(IconButton, Icons.select_all_rounded),
              )
              .onPressed,
          isNull,
        );
        if (back) {
          await tester.binding.handlePopRoute();
        } else {
          await press(tester, find.byTooltip(_labels(tester).deselectAll));
        }
        await tester.pumpAndSettle();
        expect(find.byType(ChapterActionBar), findsNothing);
        wait.complete();
        await tester.pumpAndSettle();
        expect(tester.widget<ChapterRow>(_row(2)).selected, isFalse);
        expect(state.library.edits, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a superseded reload after an edit cannot block the new rows', (
    tester,
  ) async {
    final state = await _details(tester);
    final labels = _labels(tester);
    await press(tester, _row(2), hold: true);
    final wait = Completer<void>();
    state.library.hold = wait;
    await press(tester, find.byTooltip(labels.bookmark));
    expect(state.library.hold, isNull);
    expect(state.library.edits.single.indices, [2]);
    await _completeQueue(tester, state);
    expect(tester.widget<ChapterRow>(_row(2)).info.bookmarked, isTrue);
    await press(tester, _row(4), hold: true);
    expect(tester.widget<ChapterRow>(_row(4)).selected, isTrue);
    wait.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<ChapterRow>(_row(4)).selected, isTrue);
  });

  for (final delayedSummary in [true, false]) {
    testWidgets(
      'a late result cannot clear selection ${delayedSummary ? "during" : "after"} the next refresh',
      (tester) async {
        final state = await _details(tester);
        final strings = _labels(tester);
        await press(tester, _row(2), hold: true);
        await state.library.markRead(state.id, 2, true);
        final wait = Completer<void>();
        state.library.hold = wait;
        await _completeQueue(tester, state);
        expect(state.library.hold, isNull);
        expect(
          tester
              .widget<ChapterActionBar>(find.byType(ChapterActionBar))
              .onAction,
          isNull,
        );
        state.store.response = _paused(state.id, 3);
        await state.service.queue.load();
        await tester.pumpAndSettle();
        await state.library.markRead(state.id, 2, false);
        final summary = delayedSummary ? Completer<void>() : null;
        state.library.summary = summary;
        await _completeQueue(tester, state, revision: 4);
        wait.complete();
        await tester.pumpAndSettle();
        summary?.complete();
        await tester.pumpAndSettle();
        expect(tester.widget<ChapterRow>(_row(2)).selected, isTrue);
        await press(tester, find.byTooltip(strings.bookmark));
        expect(state.library.edits.single.indices, [2]);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
