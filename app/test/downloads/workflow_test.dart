import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/sources/presentation/details_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import '../sources/fixtures.dart';
import 'queue_probe.dart';
import 'source_library_test.dart' show Store, TestCatalog;

class UnavailableLibrary extends PreviewLibrary {
  UnavailableLibrary() : super(empty: true);
  @override
  Future<List<ChapterInfo>> contents(int id) async => [
    (
      title: 'One',
      bookmarked: false,
      available: false,
      wasRead: false,
      addedAt: 0,
      uploadedAtMs: null,
    ),
    (
      title: 'Two',
      bookmarked: false,
      available: false,
      wasRead: false,
      addedAt: 0,
      uploadedAtMs: null,
    ),
  ];
}

class _Flagged extends PreviewLibrary {
  _Flagged() : super(empty: true);

  @override
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async => const ChapterHealthReport(
    totalChapters: 2,
    scannedChapters: 1,
    missingOffline: 1,
    issues: [
      ChapterHealthIssue(
        index: 0,
        title: 'Spring',
        reason: ChapterIssueReason.tooShort,
        canRepair: true,
        repairToken:
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
      ),
    ],
  );
}

void main() {
  testWidgets('book repair keeps its offline copy when the queue refuses', (
    tester,
  ) async {
    final registry = SourceRegistry(Store());
    await registry.install([testSource], null);
    final library = _Flagged();
    final catalog = TestCatalog();
    final store = QueueProbe()
      ..onRepair = () async =>
          throw const DownloadException(DownloadIssue.paused);
    final linked = SourceLibrary(library, registry, catalog, store);
    addTearDown(linked.dispose);
    final saved = await linked.save(testSource, catalog.current, []);
    final first = catalog.current.chapters.first;
    await library.storeLinked(saved.id, 0, 0, first.url, 'Saved');
    await tester.pumpWidget(NextReader(library: library, downloads: linked));
    await tester.pumpAndSettle();
    await tester.tap(find.text(saved.title).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Book actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check chapter health'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Re-download 1'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final labels = tester.element(dialog).l10n;
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(labels.healthChapterTitle(1, 'Spring')),
      ),
      findsOneWidget,
    );
    expect(find.text(labels.bookFlowRepairWarning), findsOneWidget);
    expect(store.repairs, isEmpty);
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Re-download 1')),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining(labels.downloadPendingSelection),
      findsOneWidget,
    );
    expect(find.widgetWithText(FilledButton, labels.retry), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, labels.cancel));
    await tester.pumpAndSettle();
    expect((await library.read(saved.id, 0)).text, 'Saved');
    expect(store.repairs.single.$1, saved.id);
    expect(store.repairs.single.$2.single.index, 0);
    expect(store.adds, isEmpty);
    expect(store.excludes, isEmpty);
    expect(store.starts, 0);
    expect(catalog.calls, isEmpty);
    expect(find.text('Re-download 1'), findsOneWidget);
  });

  testWidgets(
    'an incomplete backup has no source grant and cannot fetch anything',
    (tester) async {
      final library = UnavailableLibrary();
      final book = await library.importBook();
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text(book.title).first);
      await tester.pumpAndSettle();
      expect(find.text('No offline chapters'), findsOneWidget);
      expect(find.text('Download all'), findsNothing);
      expect(find.text('Read online'), findsNothing);
    },
  );
  testWidgets(
    'source and library share a book header, synopsis and online chapter reader',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final registry = SourceRegistry(Store());
      final source = testSource;
      await registry.install([source], null);
      final library = PreviewLibrary(empty: true);
      final catalog = TestCatalog();
      final linked = SourceLibrary(library, registry, catalog, QueueProbe());
      addTearDown(linked.dispose);
      await tester.pumpWidget(
        DownloadScope(
          downloads: linked,
          child: MaterialApp(
            home: DetailsPage(
              match: (source: source, book: catalog.book),
              onSave: (chosen, details, chapters, {existing}) async {
                await linked.save(
                  chosen,
                  details,
                  chapters,
                  existing: existing,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Synopsis'), findsOneWidget);
      expect(find.text('Salt.'), findsOneWidget);
      final labels = tester.element(find.byType(DetailsPage)).l10n;
      await tester.tap(find.text(labels.addToLibrary));
      await tester.pumpAndSettle();
      expect(catalog.calls, isEmpty);
      await tester.pumpWidget(NextReader(library: library, downloads: linked));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Waves').first);
      await tester.pumpAndSettle();
      expect(find.text('Synopsis'), findsOneWidget);
      expect(find.text('Salt.'), findsOneWidget);
      expect(find.text(labels.online), findsNothing);
      catalog.release.complete();
      final start = find.text('Start reading');
      await Scrollable.ensureVisible(tester.element(start), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(start.hitTestable());
      await tester.pumpAndSettle();
      expect(catalog.calls, contains('Spring'));
      expect(
        find.textContaining('Read Spring', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Next chapter'));
      await tester.pumpAndSettle();
      expect(catalog.calls, contains('Summer'));
      expect(
        find.textContaining('Read Summer', findRichText: true),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect((await library.books()).single.downloaded, 2);
      // The narrow details header can leave the second lazy row unbuilt.
      Finder row(String title) => find.widgetWithText(ChapterRow, title);
      await tester.scrollUntilVisible(
        row('Summer'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ChapterList),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      final remove = find.byTooltip(labels.deleteContent);
      expect(remove, findsNWidgets(2));
      for (final title in ['Spring', 'Summer']) {
        final action = find.descendant(of: row(title), matching: remove);
        expect(action.hitTestable(), findsOneWidget, reason: title);
      }
      expect(find.text(labels.online), findsNothing);
      await registry.enable(source.id, false);
      final chapter = find.descendant(
        of: row('Spring'),
        matching: find.text('Spring'),
      );
      await Scrollable.ensureVisible(tester.element(chapter), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(chapter.hitTestable());
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Read Spring', findRichText: true),
        findsOneWidget,
      );
      expect(catalog.calls, ['Spring', 'Summer']);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('the More tab controls a download after leaving the source', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final registry = SourceRegistry(Store());
    final source = testSource;
    await registry.install([source], null);
    final library = PreviewLibrary(empty: true);
    final catalog = TestCatalog();
    final store = QueueProbe();
    final linked = SourceLibrary(library, registry, catalog, store);
    addTearDown(linked.dispose);
    final saved = await linked.save(source, catalog.current, []);
    DownloadSnapshot snapshot(int revision, DownloadState state) =>
        DownloadSnapshot(
          revision: revision,
          wakeAfterMs: state == DownloadState.queued ? 350 : null,
          jobs: [
            DownloadJob(
              bookId: saved.id,
              title: saved.title,
              completed: 0,
              total: 2,
              state: state,
            ),
          ],
        );
    store.response = snapshot(1, DownloadState.queued);
    await linked.download(saved, [0, 1]);
    store.onControl = (operation, id) async {
      expect(id, saved.id);
      return operation == DownloadAction.pause
          ? snapshot(2, DownloadState.paused)
          : snapshot(3, DownloadState.queued);
    };
    await tester.pumpWidget(NextReader(library: library, downloads: linked));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Downloads'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Downloads'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Pause').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Paused'), findsWidgets);
    expect((await library.contents(saved.id)).first.available, isFalse);
    // The worker commits both chapters before reporting the completed queue.
    store.onWork = () async {
      final record = (await library.linkedBook(saved.id))!;
      for (final entry in record.byIndex.entries) {
        await library.storeLinked(
          saved.id,
          record.revision,
          entry.key,
          entry.value.url,
          'Offline ${entry.value.title}',
        );
      }
      return const DownloadSnapshot(revision: 4);
    };
    await tester.tap(find.byTooltip('Resume').first);
    await tester.pumpAndSettle();
    expect(find.text('No downloads'), findsWidgets);
    expect((await library.books()).single.downloaded, 2);
    expect(store.actions, [
      (DownloadAction.pause, saved.id),
      (DownloadAction.resume, saved.id),
    ]);
    expect(catalog.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
