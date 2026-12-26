part of 'visual_test.dart';

class _ReviewLibrary extends PreviewLibrary {
  _ReviewLibrary(this.strings, {this.fail = false}) : super(empty: true);

  final AppStrings strings;
  bool fail;
  int scans = 0;

  @override
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int, int)? onProgress,
    bool Function()? cancelled,
  }) async {
    scans++;
    if (fail) throw StateError('private-fixture');
    return ChapterHealthReport(
      totalChapters: 12,
      scannedChapters: 10,
      missingOffline: 2,
      issues: [
        ChapterHealthIssue(
          index: 4,
          title: strings.playgroundSampleChapter,
          reason: ChapterIssueReason.errorPage,
          canRepair: true,
          repairToken: 'fixture-only',
        ),
      ],
    );
  }
}

Future<void> _openReview(
  WidgetTester tester,
  _ReviewLibrary library, {
  required ValueChanged<int> open,
  Future<void> Function(List<ChapterHealthRepair>)? repair,
}) async {
  unawaited(
    sheet<void>(
      tester.element(find.byType(Scaffold).first),
      ChapterHealthSheet(
        library: library,
        bookId: 1,
        bookTitle: library.strings.playgroundSampleTitle,
        onOpenChapter: open,
        onRepair: repair,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _showCleanup(
  WidgetTester tester,
  AppStrings labels, {
  required bool viaMenu,
}) async {
  if (viaMenu) {
    await tester.tap(find.byTooltip(labels.downloadActions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(labels.downloadStorageCleanup));
  } else {
    await tester.tap(find.byTooltip(labels.downloadStorageCleanup));
  }
  await tester.pumpAndSettle();
  expect(find.byType(StorageCleanupPage), findsOneWidget);
}

Future<void> _reviewFrame(WidgetTester tester, String name) async {
  await _compare(tester, name);
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
}

void _reviewScenes(Size narrow) {
  testWidgets('reviewed scene health-report-ar', (tester) async {
    final labels = await _mount(
      tester,
      Preview(
        story: Story.chapterRow,
        size: narrow,
        locale: 'ar',
        scale: 1.6,
        appearance: Appearance.dark,
      ),
    );
    final library = _ReviewLibrary(labels);
    final requests = <List<ChapterHealthRepair>>[];
    final opened = <int>[];
    final pending = Completer<void>();
    await _openReview(
      tester,
      library,
      open: opened.add,
      repair: (copies) {
        requests.add(copies);
        return pending.future;
      },
    );
    await _reviewFrame(tester, 'health-report-ar');
    final repair = find.text(labels.healthRepair(1));
    expect(
      tester.getSemantics(repair),
      isSemantics(isButton: true, hasTapAction: true),
    );
    await tester.tap(repair);
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(
          labels.healthChapterTitle(5, labels.playgroundSampleChapter),
        ),
      ),
      findsOneWidget,
    );
    expect(find.text(labels.bookFlowRepairWarning), findsOneWidget);
    final confirm = find.descendant(of: dialog, matching: repair);
    await tester.tap(confirm.hitTestable());
    await tester.pumpAndSettle();
    expect(requests.single.single.index, 4);
    expect(requests.single.single.token, 'fixture-only');
    expect(
      tester.getSemantics(find.text(labels.healthRepairing)),
      isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
    );
    expect(
      tester.getSemantics(find.text(labels.close)),
      isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
    );
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ChapterHealthSheet), findsNothing);
    expect(opened, isEmpty);
  });

  testWidgets('reviewed scene health-failure-es', (tester) async {
    final labels = await _mount(
      tester,
      const Preview(
        story: Story.chapterRow,
        size: Size(540, 320),
        locale: 'es',
        scale: 2,
        appearance: Appearance.ink,
      ),
    );
    final library = _ReviewLibrary(labels, fail: true);
    final opened = <int>[];
    await _openReview(tester, library, open: opened.add);
    expect(find.textContaining('private-fixture'), findsNothing);
    await _reviewFrame(tester, 'health-failure-es');
    expect(find.text(labels.healthScanFailed), findsOneWidget);
    expect(find.text(labels.retry).hitTestable(), findsOneWidget);
    library.fail = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text(labels.retry)),
      isSemantics(isFocused: true),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(library.scans, 2);
    expect(find.text(labels.healthRepair(1)), findsNothing);
    expect(tester.takeException(), isNull);
    final open = find.text(labels.open);
    await tester.scrollUntilVisible(
      open,
      100,
      scrollable: find
          .descendant(
            of: find.byType(ChapterHealthSheet),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(opened, [4]);
  });

  testWidgets('reviewed scene cleanup-protected-fa', (tester) async {
    final labels = await _mount(
      tester,
      Preview(
        story: Story.downloads,
        scene: Scene.partial,
        size: narrow,
        locale: 'fa',
        scale: 1.6,
        appearance: Appearance.ink,
      ),
    );
    await _showCleanup(tester, labels, viaMenu: true);
    await _reviewFrame(tester, 'cleanup-protected-fa');
    expect(find.text(labels.storageHubOfflineRatio(8, 24)), findsOneWidget);
    expect(find.text(labels.storageHubProtected(8)), findsOneWidget);
    final disabled = find.text(labels.storageHubNoRead);
    await tester.ensureVisible(disabled);
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(disabled),
      isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
    );
    expect(find.byTooltip(labels.storageHubBookActions), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(DownloadsPage), findsOneWidget);
  });

  testWidgets('reviewed scene cleanup-confirm-es', (tester) async {
    final labels = await _mount(
      tester,
      Preview(
        story: Story.downloads,
        scene: Scene.empty,
        size: narrow,
        locale: 'es',
        scale: 1.6,
      ),
    );
    final service = DownloadScope.of(
      tester.element(find.byType(DownloadsPage)),
    );
    final library = service.library;
    final catalog = TestCatalog();
    final book = await library.linkSource('preview', catalog.current);
    for (final (i, chapter) in catalog.chapters.indexed) {
      await library.storeLinked(
        book.id,
        0,
        i,
        chapter.url,
        labels.playgroundSampleProse,
      );
    }
    await library.markRead(book.id, 0, true);
    await _showCleanup(tester, labels, viaMenu: false);
    final clean = find.text(labels.storageHubCleanRead(1));
    await tester.ensureVisible(clean);
    await tester.pumpAndSettle();
    await tester.tap(clean);
    await tester.pumpAndSettle();
    await _reviewFrame(tester, 'cleanup-confirm-es');
    final dialog = find.byType(AlertDialog);
    final confirm = find.descendant(of: dialog, matching: clean);
    final cancel = find.descendant(
      of: dialog,
      matching: find.text(labels.cancel),
    );
    for (final action in [cancel, confirm]) {
      expect(action.hitTestable(), findsOneWidget);
      expect(
        tester.getSemantics(action),
        isSemantics(isButton: true, hasTapAction: true),
      );
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text(labels.storageHubRemoved(1)), findsNothing);
    expect((await library.contents(book.id)).every((c) => c.available), isTrue);
    await tester.tap(clean);
    await tester.pumpAndSettle();
    final detail = find.descendant(
      of: dialog,
      matching: find.textContaining(labels.storageHubCleanDetail(1, 1)),
    );
    expect(find.textContaining(labels.bookFlowCleanupWarning), findsOneWidget);
    await Scrollable.ensureVisible(tester.element(detail), alignment: 1);
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(detail).dy,
      lessThanOrEqualTo(tester.getTopLeft(cancel).dy),
    );
    await tester.tap(confirm.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text(labels.storageHubRemoved(1)), findsOneWidget);
    final rows = await library.contents(book.id);
    expect(rows.first.available, isFalse);
    expect(rows.last.available, isTrue);
  });
}
