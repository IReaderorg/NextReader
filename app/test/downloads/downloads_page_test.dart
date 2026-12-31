import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/design/mira.dart';
import 'package:omnira/features/downloads/data/download_errors.dart';
import 'package:omnira/features/downloads/domain/downloads.dart';
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/presentation/download_delay.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/downloads/presentation/downloads_page.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/video/presentation/offline_media_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';

import 'queue_probe.dart' show QueueProbe;
import 'source_library_test.dart' show Store, TestCatalog;

void main() {
  late QueueProbe store;
  late SourceLibrary service;
  late Book book;

  late _QueueLibrary library;

  setUp(() async {
    library = _QueueLibrary();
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

  testWidgets('downloaded books reopen after the completed queue disappears', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final opened = <int>[];
    store.response = const DownloadSnapshot(revision: 2);
    for (var open = 0; open < 2; open++) {
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: DownloadScope(
            downloads: service,
            onOpenBook: (_, row) async => opened.add(row.id),
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppStrings.delegates,
              supportedLocales: AppStrings.supportedLocales,
              home: const DownloadsPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(DownloadsPage)).l10n;
      expect(find.text(book.title), findsNothing);
      await tester.tap(find.text(strings.downloaded));
      await tester.pumpAndSettle();
      expect(find.text(book.title), findsOneWidget);
      expect(find.text(strings.bookOfflineStatus(3, 3)), findsOneWidget);
      await tester.tap(find.text(book.title));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.downloadQueue));
      await tester.pumpAndSettle();
      expect(find.text(book.title), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    expect(opened, [book.id, book.id]);
    expect(store.actions, isEmpty);
    expect(store.starts, 0);
  });

  testWidgets('legacy pacing is unchanged until a valid delay is saved', (
    tester,
  ) async {
    final pacing = _Pacing();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDownloadDelay(context, pacing),
              child: Text(context.l10n.tuningDownloadDelay),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.min, 0);
    expect(slider.max, 10000);
    expect(slider.value, 250);
    expect(pacing.saved, isNull);
    slider.onChanged!(0);
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(Slider)).l10n;
    await tester.tap(find.text(s.save));
    await tester.pumpAndSettle();
    expect(pacing.saved, (250, 0));
  });

  testWidgets(
    'RTL rows follow the last measured rate without rebuilding titles',
    (tester) async {
      var revision = 0;
      DownloadSnapshot snapshot(int? rate, {bool paused = false}) =>
          DownloadSnapshot(
            revision: ++revision,
            jobs: [
              DownloadJob(
                bookId: book.id,
                title: book.title,
                total: 3,
                completed: 1,
                state: paused ? DownloadState.paused : DownloadState.queued,
                lastChapterBytesPerSecond: rate,
              ),
            ],
          );
      store.response = snapshot(null);
      await mount(tester, const Locale('ar'));
      final s = tester.element(find.byType(DownloadsPage)).l10n;
      final title = tester.widget<Text>(find.text(book.title));
      final rate = find.text(s.downloadLastRate(8192));
      expect(rate, findsNothing);
      expect(find.text(s.downloadActiveProgress(1, 3)), findsOneWidget);
      for (final value in [8192, 0, 8192, null]) {
        store.response = snapshot(value);
        await service.queue.load();
        await tester.pumpAndSettle();
        expect(rate, value == 8192 ? findsOneWidget : findsNothing);
        expect(find.text(s.downloadLastRate(0)), findsNothing);
        expect(tester.widget<Text>(find.text(book.title)), same(title));
      }
      store.response = snapshot(8192, paused: true);
      await service.queue.load();
      await tester.pumpAndSettle();
      expect(find.text(s.downloadPausedProgress(1, 3)), findsOneWidget);
      expect(rate, findsNothing);
      expect(store.actions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'resume retires a pending detail lookup without unlocking its replacement',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final opened = <int>[];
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
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: DownloadScope(
            downloads: service,
            onOpenBook: (_, row) async {
              opened.add(row.id);
            },
            child: MaterialApp(
              localizationsDelegates: AppStrings.delegates,
              supportedLocales: AppStrings.supportedLocales,
              home: const DownloadsPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(DownloadsPage)).l10n;
      final details = find.byTooltip(s.bookFlowOpenDetails(book.title));
      final retired = Completer<void>();
      library.delayNextRead = retired;
      await tester.tap(details);
      await tester.pump();
      expect(library.delayNextRead, isNull);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      final current = Completer<void>();
      library.delayNextRead = current;
      await tester.tap(details);
      await tester.pump();
      expect(library.delayNextRead, isNull);

      retired.complete();
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      current.complete();
      await tester.pumpAndSettle();
      expect(opened, [book.id]);
      expect(store.actions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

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
    expect(find.text(s.downloadQueuedProgress(1, 3)), findsOneWidget);
    expect(find.text(s.downloadActiveProgress(1, 3)), findsNothing);
    expect(store.starts, 1);
    final restart = find.text(s.bookFlowQueueRestart);
    expect(restart, findsOneWidget);
    final release = Completer<void>();
    store.onWork = () async {
      await release.future;
      store.response = const DownloadSnapshot(revision: 4);
      return store.response;
    };
    await tester.ensureVisible(restart);
    await tester.pumpAndSettle();
    await tester.tap(restart);
    await tester.pump();
    final button = find.ancestor(
      of: restart,
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    expect(find.text(s.downloadQueuedProgress(1, 3)), findsOneWidget);
    release.complete();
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

  testWidgets('a legacy selection expires on an identical replacement job', (
    tester,
  ) async {
    final jobs = [
      DownloadJob(
        bookId: book.id,
        title: book.title,
        total: book.count,
        completed: 0,
        state: DownloadState.paused,
      ),
    ];
    store.response = DownloadSnapshot(revision: 1, jobs: jobs);
    await mount(tester, const Locale('en'));
    final s = tester.element(find.byType(DownloadsPage)).l10n;
    await tester.tap(find.byTooltip(s.downloadActions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.selectAll));
    await tester.pumpAndSettle();
    final selection = find.text(s.downloadSelectionCount(s.formatNumber(1)));
    expect(selection, findsOneWidget);
    await service.queue.load();
    await tester.pumpAndSettle();
    expect(selection, findsOneWidget);
    store.response = DownloadSnapshot(revision: 3, jobs: jobs);
    await service.queue.load();
    await tester.pumpAndSettle();
    expect(selection, findsNothing);
    expect(find.text(book.title), findsOneWidget);
    expect(store.actions, isEmpty);
    expect(store.starts, 0);
  });

  testWidgets('an overtaken legacy pause never advances to a replacement job', (
    tester,
  ) async {
    final other = await library.saveBook('Rain', 'Ada', [
      (title: 'First', text: 'Rain'),
    ]);
    DownloadJob job(Book row, DownloadState state) => DownloadJob(
      bookId: row.id,
      title: row.title,
      total: row.count,
      completed: 0,
      state: state,
    );
    DownloadSnapshot snapshot(int revision, DownloadState first) =>
        DownloadSnapshot(
          revision: revision,
          jobs: [job(book, first), job(other, DownloadState.queued)],
        );
    store.response = snapshot(1, DownloadState.queued);
    final reply = Completer<DownloadSnapshot>();
    store.onControl = (_, _) => reply.future;
    await mount(tester, const Locale('en'));
    final s = tester.element(find.byType(DownloadsPage)).l10n;
    await tester.tap(find.byTooltip(s.downloadActions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.bookFlowPauseQueue(2)));
    await tester.pumpAndSettle();
    expect(store.actions, [(DownloadAction.pause, book.id)]);

    // The second job left the queue and was added again with identical fields.
    store.response = snapshot(4, DownloadState.paused);
    await service.queue.load();
    await tester.pump();
    reply.complete(snapshot(2, DownloadState.paused));
    await tester.pumpAndSettle();
    expect(store.actions, [(DownloadAction.pause, book.id)]);
    expect(service.queue.revision, 4);
    expect(find.text(s.downloadChanged), findsOneWidget);
    expect(find.text(s.bookFlowQueueProgress(2, 2)), findsNothing);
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
      expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.confused);
      expect(find.text(s.downloadEmpty), findsNothing);
      await drag.up();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(s.clearFilters));
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.clearFilters));
      await tester.pumpAndSettle();
      expect(cover, findsOneWidget);
      expect(find.text(s.noResultsFound), findsNothing);
      expect(find.byType(MissingBookCover), findsOneWidget);
      expect(find.byType(Mira), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'returning to an empty queue reads restored jobs and app resume picks up completion',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await mount(tester, const Locale('es'));
      expect(find.text('Sin descargas'), findsOneWidget);
      expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.sleeping);
      final labels = tester.element(find.byType(DownloadsPage)).l10n;
      expect(find.text(labels.downloadStorageCleanup), findsOneWidget);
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
      expect(find.text(labels.downloadEmpty), findsNothing);
      expect(find.byType(MissingBookCover), findsOneWidget);
      expect(find.byType(Mira), findsNothing);
      expect(store.starts, 0);
      expect(store.polls, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      store.response = const DownloadSnapshot(revision: 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Sin descargas'), findsOneWidget);
      expect(tester.widget<Mira>(find.byType(Mira)).pose, MiraPose.sleeping);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('recovery follows the current failure for the same book', (
    tester,
  ) async {
    DownloadSnapshot failed(int revision, DownloadFailure failure) =>
        DownloadSnapshot(
          revision: revision,
          jobs: [
            DownloadJob(
              bookId: book.id,
              title: book.title,
              total: 3,
              completed: 1,
              state: DownloadState.failed,
              failure: failure,
            ),
          ],
        );
    store.response = failed(1, DownloadFailure.network);
    store.onControl = (action, id) async {
      store.response = failed(2, DownloadFailure.changed);
      return store.response;
    };
    await mount(tester, const Locale('es'));
    final s = tester.element(find.byType(DownloadsPage)).l10n;
    expect(find.text(s.downloadNetwork), findsOneWidget);
    await tester.tap(find.byTooltip(s.retry).hitTestable());
    await tester.pumpAndSettle();
    expect(store.actions, [(DownloadAction.resume, book.id)]);
    expect(find.text(s.downloadNetwork), findsNothing);
    expect(find.text(s.downloadChanged), findsOneWidget);
    expect(find.byTooltip(s.retry), findsNothing);
    expect(find.byTooltip(s.cancelDownload).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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

  testWidgets(
    'DownloadsPage embeds OfflineMediaPage in its third tab and hides it in incognito',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      store.response = const DownloadSnapshot(revision: 2);
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: DownloadScope(
            downloads: service,
            onOpenBook: (_, _) async {},
            child: MaterialApp(
              localizationsDelegates: AppStrings.delegates,
              supportedLocales: AppStrings.supportedLocales,
              home: const DownloadsPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final s = tester.element(find.byType(DownloadsPage)).l10n;
      expect(find.widgetWithText(Tab, s.downloadQueue), findsOneWidget);
      expect(find.widgetWithText(Tab, s.downloaded), findsOneWidget);
      expect(find.widgetWithText(Tab, s.videoOffline), findsOneWidget);
      expect(find.byType(OfflineMediaPage), findsNothing);

      await tester.tap(find.widgetWithText(Tab, s.videoOffline));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(OfflineMediaPage), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);

      await settings.update(incognito: true);
      await tester.pumpAndSettle();
      expect(find.byType(OfflineMediaPage), findsNothing);
      expect(find.widgetWithText(Tab, s.videoOffline), findsNothing);
      expect(find.widgetWithText(Tab, s.downloaded), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

class _Pacing implements DownloadPacing {
  (int, int)? saved;
  @override
  Future<int> delay() async => 250;
  @override
  Future<void> setDelay({
    required int expected,
    required int milliseconds,
  }) async {
    saved = (expected, milliseconds);
  }
}

class _QueueLibrary extends PreviewLibrary {
  _QueueLibrary() : super(empty: true);

  Completer<void>? delayNextRead;

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    final delay = delayNextRead;
    delayNextRead = null;
    if (delay != null) await delay.future;
    return super.shelfPage(ids);
  }
}
