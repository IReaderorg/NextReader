import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/data/download_errors.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/downloads/presentation/downloads_page.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_cover.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import 'queue_probe.dart' show QueueProbe;
import 'source_library_test.dart' show Store, TestCatalog;

void main() {
  late QueueProbe store;
  late SourceLibrary service;
  late Book book;

  setUp(() async {
    final library = PreviewLibrary(empty: true);
    book = await library.saveBook('Tide', 'Ada', [
      for (var i = 0; i < 3; i++) (title: 'Chapter $i', text: 'Test'),
    ]);
    store = QueueProbe();
    service = SourceLibrary(
      library,
      SourceRegistry(Store()),
      TestCatalog(),
      store,
    );
    addTearDown(service.dispose);
  });

  Future<void> mount(WidgetTester tester, Locale locale) async {
    tester.view
      ..physicalSize = const Size(320, 690)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      DownloadScope(
        downloads: service,
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: const DownloadsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a late poll preserves Restart after Resume hits a busy worker', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    DownloadSnapshot snapshot(int revision, DownloadState state) =>
        DownloadSnapshot(
          revision: revision,
          wakeAfterMs: state == DownloadState.queued ? 350 : null,
          jobs: [
            DownloadJob(
              bookId: book.id,
              title: book.title,
              total: 3,
              completed: 1,
              state: state,
            ),
          ],
        );

    final pending = Completer<DownloadSnapshot?>();
    store.response = snapshot(1, DownloadState.queued);
    store.onPoll = () => pending.future;
    store.onControl = (action, id) async {
      expect(id, book.id);
      store.response = action == DownloadAction.pause
          ? snapshot(2, DownloadState.paused)
          : snapshot(3, DownloadState.queued);
      return store.response;
    };
    store.onWork = () =>
        checkedDownload(() => Future<DownloadSnapshot>.error('downloads.busy'));
    await mount(tester, const Locale('en'));
    final s = tester.element(find.byType(DownloadsPage)).l10n;
    await tester.pump(const Duration(milliseconds: 350));
    expect(store.polls, [1]);
    await tester.tap(find.byTooltip(s.pause).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(s.resume).last);
    await tester.pumpAndSettle();
    expect(service.queue.issue, DownloadIssue.busy);
    expect(find.text(s.downloadBusy), findsWidgets);

    // The older read finished after Resume committed, without new progress.
    pending.complete(snapshot(3, DownloadState.queued));
    await tester.pumpAndSettle();
    expect(service.queue.issue, DownloadIssue.busy);
    expect(service.queue.jobs.single.completed, 1);
    expect(store.starts, 1);
    final restart = find.text(s.bookFlowQueueRestart);
    expect(restart, findsOneWidget);
    store.onWork = () async {
      store.response = const DownloadSnapshot(revision: 4);
      return store.response;
    };
    await tester.ensureVisible(restart);
    await tester.pumpAndSettle();
    await tester.tap(restart);
    await tester.pumpAndSettle();
    expect(store.starts, 2);
    expect(store.actions, [
      (DownloadAction.pause, book.id),
      (DownloadAction.resume, book.id),
    ]);
    expect(store.adds, isEmpty);
    expect(service.queue.issue, isNull);
    expect(service.queue.jobs, isEmpty);
    expect(restart, findsNothing);
  });

  testWidgets(
    'select all pauses and resumes only the two matching queue jobs',
    (tester) async {
      Future<Book> wave(String title) => service.library.saveBook(
        title,
        'Ada',
        [(title: 'First', text: title)],
      );
      final rows = [await wave('Wave A'), book, await wave('Wave B')];
      DownloadJob job(Book row, DownloadState state) => DownloadJob(
        bookId: row.id,
        title: row.title,
        total: row.count,
        completed: row.count - 1,
        state: state,
      );
      final initial = [for (final row in rows) job(row, DownloadState.queued)];
      store.response = DownloadSnapshot(revision: 1, jobs: initial);
      store.onControl = (action, id) async {
        final jobs = store.response.jobs.toList();
        final index = jobs.indexWhere((row) => row.bookId == id);
        jobs[index] = job(
          rows[index],
          action == DownloadAction.pause
              ? DownloadState.paused
              : DownloadState.queued,
        );
        store.response = DownloadSnapshot(
          revision: store.response.revision + 1,
          jobs: jobs,
        );
        return store.response;
      };
      await mount(tester, const Locale('en'));
      final s = tester.element(find.byType(DownloadsPage)).l10n;
      await tester.tap(find.byTooltip(s.downloadSearch));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Wave');
      await tester.pumpAndSettle();

      Future<void> command(String label) async {
        await tester.tap(find.byTooltip(s.downloadActions));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      for (final pause in [true, false]) {
        expect(find.text(rows.first.title), findsOneWidget);
        expect(find.text(rows.last.title), findsOneWidget);
        expect(find.text(book.title), findsNothing);
        await command(s.selectAll);
        expect(
          find.text(s.downloadSelectionCount(s.formatNumber(2))),
          findsOneWidget,
        );
        await command(
          pause ? s.bookFlowPauseSelected(2) : s.bookFlowResumeSelected(2),
        );
        expect(store.actions, [
          (DownloadAction.pause, rows.first.id),
          (DownloadAction.pause, rows.last.id),
          if (!pause) ...[
            (DownloadAction.resume, rows.first.id),
            (DownloadAction.resume, rows.last.id),
          ],
        ]);
        final state = pause ? DownloadState.paused : DownloadState.queued;
        expect(service.queue.jobs.map((j) => (j.bookId, j.state)), [
          (rows.first.id, state),
          (book.id, DownloadState.queued),
          (rows.last.id, state),
        ]);
        expect(service.queue.jobs[1], same(initial[1]));
        expect(find.text(s.bookFlowQueueProgress(2, 2)), findsOneWidget);
      }
      await tester.tap(find.byTooltip(s.closeSearch));
      await tester.pumpAndSettle();
      expect(find.text(book.title), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'clearing a queue emptied mid-drag loads previously unseen covers',
    (tester) async {
      DownloadJob job(Book row) => DownloadJob(
        bookId: row.id,
        title: row.title,
        total: row.count,
        completed: 0,
        state: DownloadState.paused,
      );
      final matches = <DownloadJob>[];
      for (var i = 0; i < 10; i++) {
        final row = await service.library.saveBook('Wave $i', 'Ada', [
          (title: 'First', text: 'Test'),
        ]);
        matches.add(job(row));
      }
      store.response = DownloadSnapshot(
        revision: 1,
        jobs: [...matches, job(book)],
      );
      await mount(tester, const Locale('en'));
      final s = tester.element(find.byType(DownloadsPage)).l10n;
      await tester.tap(find.byTooltip(s.downloadSearch));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Wave');
      await tester.pumpAndSettle();
      final cover = find.byWidgetPredicate(
        (widget) => widget is BookCover && widget.book.id == book.id,
      );
      expect(find.byType(BookCover), findsWidgets);
      expect(cover, findsNothing);

      final list = find.byType(ListView);
      final drag = await tester.startGesture(tester.getCenter(list));
      await drag.moveBy(const Offset(0, -80));
      await tester.pump();
      final scroll = tester.widget<ListView>(list).controller!;
      expect(scroll.position.isScrollingNotifier.value, isTrue);
      store.response = DownloadSnapshot(revision: 2, jobs: [job(book)]);
      await service.queue.load();
      await tester.pumpAndSettle();
      expect(find.text(s.noResultsFound), findsOneWidget);
      await drag.up();
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.clearFilters));
      await tester.pumpAndSettle();
      expect(cover, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'returning to an empty queue reads restored jobs and app resume picks up completion',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await mount(tester, const Locale('es'));
      expect(find.text('Sin descargas'), findsOneWidget);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      final covering = navigator.push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: SizedBox())),
      );
      await tester.pumpAndSettle();
      store.response = DownloadSnapshot(
        revision: 1,
        jobs: [
          DownloadJob(
            bookId: book.id,
            title: book.title,
            total: 3,
            completed: 1,
            state: DownloadState.paused,
          ),
        ],
      );
      navigator.pop();
      await tester.pumpAndSettle();
      await covering;
      expect(find.textContaining('En pausa'), findsWidgets);
      expect(store.starts, 0);
      expect(store.polls, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      store.response = const DownloadSnapshot(revision: 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Sin descargas'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'RTL verification remains failed after cancellation and never exposes a raw error',
    (tester) async {
      var prompts = 0;
      store.response = DownloadSnapshot(
        revision: 1,
        jobs: [
          DownloadJob(
            bookId: book.id,
            title: book.title,
            total: 3,
            completed: 1,
            state: DownloadState.failed,
            failure: DownloadFailure.verification,
          ),
        ],
        verification: DownloadVerification(book.id, () async {
          prompts++;
          throw const DownloadException(DownloadIssue.verification);
        }),
      );
      await mount(tester, const Locale('fa'));
      final context = tester.element(find.byType(DownloadsPage));
      final strings = context.l10n;
      expect(Directionality.of(context), TextDirection.rtl);
      expect(prompts, 0);
      expect(find.textContaining('تأیید در مرورگر'), findsOneWidget);
      await tester.tap(find.byTooltip(strings.resume).last);
      await tester.pumpAndSettle();
      expect(prompts, 1);
      expect(find.text(strings.downloadVerificationFailed), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text(strings.downloadVerificationFailed),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.liveRegion == true,
          ),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('DownloadException'), findsNothing);
      expect(service.queue.jobs.single.failure, DownloadFailure.verification);
      expect(store.starts, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
