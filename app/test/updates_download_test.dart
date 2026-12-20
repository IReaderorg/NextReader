import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/downloads/domain/downloads.dart';
import 'package:nextreader/features/downloads/domain/linked_library.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/downloads/download_services.dart';
import 'package:nextreader/features/downloads/presentation/downloads_page.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

import 'downloads/queue_probe.dart';
import 'downloads/source_library_test.dart' show Store, TestCatalog;

class _Updates extends PreviewLibrary {
  _Updates() : super(empty: true);

  final store = QueueProbe()
    ..response = const DownloadSnapshot(revision: 1, jobs: [active]);
  final catalog = TestCatalog();
  late final downloads = SourceLibrary(
    this,
    SourceRegistry(Store()),
    catalog,
    store,
  );
  final opened = <int?>[];
  final marks = <(int, int, bool)>[];
  final requests = <int>[];
  final offsets = <int>[];
  bool failLoad = false;
  int changes = 0;
  bool mapped = true;
  Completer<void>? wait;

  @override
  Future<LinkedBook?> linkedBook(int id) async {
    requests.add(id);
    await wait?.future;
    return LinkedBook(
      sourceId: 'shelf',
      details: catalog.current,
      ordinals: [2, mapped ? 7 : 6],
    );
  }

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
  }) async {
    offsets.add(offset);
    if (failLoad) throw StateError('failed refresh');
    return [
      for (final index in [7, 2])
        (
          bookId: 2,
          index: index,
          time: 1000.0,
          title: 'Echo',
          available: index == 2,
          wasRead: index == 2,
        ),
    ];
  }

  @override
  Future<void> markRead(int id, int index, bool value) async {
    marks.add((id, index, value));
  }

  Future<AppStrings> show(
    WidgetTester tester, {
    bool history = false,
    bool narrow = false,
  }) async {
    if (narrow) {
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    await tester.pumpWidget(
      DownloadScope(
        downloads: downloads,
        child: MaterialApp(
          locale: Locale(narrow ? 'ar' : 'en'),
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          theme: ReaderDesign.theme(
            Palette.system,
            narrow ? Brightness.dark : Brightness.light,
          ),
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(
                size: narrow ? const Size(320, 800) : const Size(800, 600),
                textScaler: TextScaler.linear(narrow ? 2 : 1),
              ),
              child: ActivityPage(
                library: this,
                history: history,
                books: [
                  const Book(id: 2, title: 'Tide', author: 'Artist', count: 8),
                ],
                open: (_, index) async => opened.add(index),
                onChanged: () => changes++,
                onRefresh: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(ActivityPage)).l10n;
  }
}

void main() {
  late _Updates library;
  setUp(() => library = _Updates());
  tearDown(() => library.downloads.dispose());

  testWidgets(
    'Updates queues one exact missing ordinal and keeps reader actions',
    (tester) async {
      final s = await library.show(tester);
      final download = find.byTooltip(s.download);
      expect(download, findsOneWidget);
      expect(library.requests, isEmpty);
      expect(
        find.bySemanticsLabel(RegExp(RegExp.escape(s.offline))),
        findsOneWidget,
      );
      await tester.tap(find.text('Echo').last);
      await tester.tap(find.text('Echo').first);
      await tester.longPress(find.text('Echo').last);
      expect(library.opened, [2, null, null]);
      await tester.tap(find.byTooltip(s.markAsRead));
      await tester.pumpAndSettle();
      expect(library.marks, [(2, 7, true)]);
      final added = Completer<DownloadSnapshot>();
      library.store.onAdd = () => added.future;
      final target = tester.getCenter(download);
      await tester.tap(download);
      await tester.tap(download);
      await tester.pump();
      await tester.tapAt(target);
      expect(library.requests, [2]);
      expect(library.store.adds.single.$1, 2);
      expect(library.store.adds.single.$2, [7]);
      expect(library.store.selections, isEmpty);
      expect(library.opened, [2, null, null]);
      added.complete(library.store.response);
      await tester.pumpAndSettle();
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);
      expect(library.changes, 1);
      expect(download, findsNothing);
      await tester.tap(find.byTooltip(s.downloads));
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsPage), findsOneWidget);
      expect(library.store.adds, hasLength(1));
      await tester.pageBack();
      await tester.pumpAndSettle();
      library.store.response = const DownloadSnapshot(revision: 2);
      await library.downloads.queue.load();
      await tester.pumpAndSettle();
      expect(library.changes, 2);
      expect(download, findsOneWidget);
    },
  );

  testWidgets(
    'missing source mapping and refused queue admission can be retried',
    (tester) async {
      library.mapped = false;
      final s = await library.show(tester);
      final download = find.byTooltip(s.download);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(library.store.adds, isEmpty);
      expect(find.text(s.downloadUnavailable), findsOneWidget);
      library.mapped = true;
      library.store.onAdd = () async =>
          throw const DownloadException(DownloadIssue.limit);
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(find.text(s.downloadLimit), findsOneWidget);
      expect(find.text(s.downloadQueuedChapters(1)), findsNothing);
      library.store.onAdd = null;
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(library.store.adds, hasLength(2));
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);
    },
  );

  testWidgets(
    'an absent job never claims a queued chapter and refreshes the row',
    (tester) async {
      library.store.response = const DownloadSnapshot(revision: 2);
      final s = await library.show(tester);
      await tester.tap(find.byTooltip(s.download));
      await tester.pumpAndSettle();
      expect(library.store.adds.single.$2, [7]);
      expect(find.text(s.downloadQueuedChapters(1)), findsNothing);
      expect(library.changes, 1);
    },
  );

  testWidgets('a late source lookup cannot queue from History', (tester) async {
    library.wait = Completer<void>();
    final s = await library.show(tester);
    await tester.tap(find.byTooltip(s.download));
    await tester.pump();
    expect(library.requests, [2]);
    await library.show(tester, history: true);
    library.wait!.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip(s.download), findsNothing);
    expect(find.byTooltip(s.activityRemove), findsNWidgets(2));
    expect(library.store.adds, isEmpty);
    expect(library.changes, 0);
  });

  testWidgets(
    'Arabic Updates keeps the download action reachable at 320 dp and 2x',
    (tester) async {
      final s = await library.show(tester, narrow: true);
      final download = find.byTooltip(s.download);
      expect(Directionality.of(tester.element(download)), TextDirection.rtl);
      expect(
        tester.getSize(download).shortestSide,
        greaterThanOrEqualTo(Space.target),
      );
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(library.store.adds.single.$2, [7]);
      expect(find.text(s.downloadQueuedChapters(1)), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('retry after a failed Updates refresh starts at the first page', (
    tester,
  ) async {
    final s = await library.show(tester);
    library.failLoad = true;
    await library.show(tester);
    expect(find.text(s.retry), findsOneWidget);
    expect(find.byTooltip(s.download), findsNothing);
    library.failLoad = false;
    await tester.tap(find.text(s.retry));
    await tester.pumpAndSettle();
    expect(library.offsets, [0, 0, 0]);
    expect(find.text(s.retry), findsNothing);
    expect(find.text('Echo'), findsNWidgets(2));
  });
}
