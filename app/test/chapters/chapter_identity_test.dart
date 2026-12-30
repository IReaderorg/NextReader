import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_view.dart';
import 'package:omnira/features/reader/presentation/notebook/notebook.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';

import '../downloads/queue_probe.dart';
import '../downloads/source_library_test.dart' show Store, TestCatalog;
import 'fixtures.dart';

class _Settings extends ReadingPreferences {
  _Settings() : super(null);

  Completer<void>? saving;

  @override
  Future<void> saveChapterView(int bookId, String value) async {
    final wait = saving;
    saving = null;
    if (wait != null) await wait.future;
    await super.saveChapterView(bookId, value);
  }
}

class _Library extends ChapterLibrary {
  int contentsReads = 0;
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
    contentsReads++;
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
  _Settings settings,
  QueueProbe store,
  SourceLibrary service,
});

// A deliberately blocked chapter read keeps the search progress bar ticking.
Future<void> _pumpPending(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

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
  final blocked = state.library.hold != null || state.library.summary != null;
  state.store.response = DownloadSnapshot(revision: revision);
  await state.service.queue.load();
  if (blocked) {
    await _pumpPending(tester);
  } else {
    await tester.pumpAndSettle();
  }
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
  final settings = _Settings();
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
  return (
    id: id,
    library: library,
    settings: settings,
    store: store,
    service: service,
  );
}

void main() {
  testWidgets('a compact chapter keeps separate read and transfer targets', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 680);
    addTearDown(tester.view.reset);
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChapterRow(
            index: 1,
            info: const (
              title: 'Two',
              available: false,
              wasRead: false,
              bookmarked: false,
              addedAt: 0.0,
              uploadedAtMs: null,
            ),
            current: false,
            selected: false,
            selecting: false,
            mapped: true,
            numbersOnly: false,
            open: () => calls.add('read'),
            select: () => calls.add('select'),
            transfer: () => calls.add('transfer'),
          ),
        ),
      ),
    );
    final row = _row(1);
    expect(MediaQuery.sizeOf(tester.element(row)).width, 320);
    final download = _labels(tester).download;
    final action = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == download,
    );
    expect(tester.getSize(row).height, inInclusiveRange(48, 56));
    expect(tester.getSize(action).shortestSide, greaterThanOrEqualTo(48));
    await tester.tap(action);
    await tester.tap(find.text('Two'));
    await tester.longPress(find.text('Two'));
    expect(calls, ['transfer', 'read', 'select']);
  });

  for (final search in [true, false]) {
    testWidgets(
      'Find Current Chapter explains a hidden row and preserves the ${search ? "query" : "filter"}',
      (tester) async {
        final state = await _details(tester);
        final strings = _labels(tester);
        if (search) {
          await tester.enterText(find.byType(TextField), 'Other');
          await tester.pumpAndSettle();
        } else {
          await state.library.markRead(state.id, 2, true);
          await _completeQueue(tester, state);
        }
        expect(_row(2), findsNothing);
        expect(find.byTooltip(strings.findCurrentChapter), findsOneWidget);
        await press(tester, find.byTooltip(strings.findCurrentChapter));
        expect(
          find.text('La búsqueda o los filtros ocultan el capítulo actual.'),
          findsOneWidget,
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          search ? 'Other' : ' Echo ',
        );
        expect(
          tester
              .widgetList<ChapterRow>(find.byType(ChapterRow))
              .map((row) => row.index),
          search ? [3, 1] : [4, 0],
        );
        expect((await state.library.books()).single.chapter, 2);
      },
    );
  }

  testWidgets(
    'submitting chapter search keeps matches and clearing returns focus before closing',
    (tester) async {
      final state = await _details(tester);
      final field = find.byType(TextField);
      final input = find.byType(EditableText);
      FocusNode focus() => tester.widget<EditableText>(input).focusNode;
      final strings = _labels(tester);
      expect(strings.clearSearch, 'Borrar búsqueda');
      expect(
        tester.widget<TextField>(field).textInputAction,
        TextInputAction.search,
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(focus().hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(_row(1), findsNothing);
      expect(_row(2), findsOneWidget);
      await press(tester, find.byTooltip(strings.clearSearch));
      expect(focus().hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(
        tester
            .widgetList<ChapterRow>(find.byType(ChapterRow))
            .map((row) => row.index),
        [4, 3, 2, 1, 0],
      );
      await press(
        tester,
        find.descendant(of: field, matching: find.byTooltip(strings.close)),
      );
      expect(field, findsNothing);
      expect(state.library.edits, isEmpty);
    },
  );

  testWidgets('selection cannot expand a search by clearing the query', (
    tester,
  ) async {
    final state = await _details(tester);
    final strings = _labels(tester);
    await press(tester, _row(2), hold: true);
    final clear = find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == strings.clearSearch,
    );
    expect(tester.widget<IconButton>(clear).onPressed, isNull);
    await press(tester, find.byTooltip(strings.selectAll));
    await press(tester, find.byTooltip(strings.bookmark));
    expect(state.library.edits.single.indices, [0, 2, 4]);
  });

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
      final resume = find.byType(FloatingActionButton);
      expect(
        tester.widget<FloatingActionButton>(resume).tooltip,
        strings.continueReading,
      );
      await press(tester, resume);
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
    final reads = state.library.contentsReads;
    state.settings.saving = wait;
    final strings = _labels(tester);
    await press(tester, find.byTooltip(strings.filterAndSort));
    await press(tester, find.text(strings.sort));
    await tester.dragUntilVisible(
      find.text(strings.title),
      find.byType(ListView).hitTestable().last,
      const Offset(0, -160),
    );
    await press(tester, find.text(strings.title));
    await press(tester, find.text(strings.done));
    expect(state.settings.saving, isNull);
    expect(state.library.contentsReads, reads);
    expect(tester.widget<ChapterRow>(_row(4)).select, isNull);
    wait.complete();
    await tester.pumpAndSettle();
    expect(state.library.contentsReads, reads);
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
          await tester.tap(find.byTooltip(_labels(tester).deselectAll));
        }
        await _pumpPending(tester);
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
    await tester.tap(find.byTooltip(labels.bookmark));
    await _pumpPending(tester);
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
        await _pumpPending(tester);
        await state.library.markRead(state.id, 2, false);
        final summary = delayedSummary ? Completer<void>() : null;
        state.library.summary = summary;
        await _completeQueue(tester, state, revision: 4);
        wait.complete();
        await _pumpPending(tester);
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
