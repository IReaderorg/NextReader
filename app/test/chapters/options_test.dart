import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_options.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_transfers.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_view.dart';

import 'fixtures.dart';

void main() {
  testWidgets('search and filters stay adjacent when chapter tools wrap', (
    tester,
  ) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final actions = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: SizedBox(
              width: 252,
              child: ChapterTools(
                view: const ChapterView(),
                visibleCount: 2,
                totalCount: 12,
                active: true,
                search: null,
                searchFocus: focus,
                onSearch: () => actions.add('search'),
                onOptions: () => actions.add('filter'),
                onQuery: (_) {},
                onView: (_) {},
                onDownload: () {},
                onLocate: () {},
                onFirstUnread: () {},
                onJump: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final search = find.byIcon(Icons.search_rounded);
    final filter = find.byIcon(Icons.tune_rounded);
    expect(tester.getCenter(search).dy, tester.getCenter(filter).dy);
    expect(
      tester.getCenter(search).dx,
      greaterThan(tester.getCenter(filter).dx),
    );
    await tester.tap(search);
    await tester.tap(filter);
    expect(actions, ['search', 'filter']);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 392.0]) {
    testWidgets(
      'chapter tools stay on a single compact row at phone width $width',
      (tester) async {
        final focus = FocusNode();
        addTearDown(focus.dispose);
        final calls = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: width,
                child: ChapterTools(
                  view: const ChapterView(),
                  visibleCount: 973,
                  totalCount: 973,
                  active: true,
                  search: null,
                  searchFocus: focus,
                  onSearch: () => calls.add('search'),
                  onOptions: () => calls.add('filter'),
                  onQuery: (_) {},
                  onView: (_) {},
                  onDownload: () => calls.add('download'),
                  onLocate: () => calls.add('locate'),
                  onFirstUnread: () => calls.add('unread'),
                  onJump: () => calls.add('jump'),
                ),
              ),
            ),
          ),
        );
        final heading = find.text('Chapters');
        final download = find.byIcon(Icons.download_outlined);
        final search = find.byIcon(Icons.search_rounded);
        final filter = find.byIcon(Icons.tune_rounded);
        final more = find.byIcon(Icons.more_vert_rounded);
        expect(find.text('973 chapters'), findsOneWidget);
        expect(
          (tester.getCenter(download).dy - tester.getCenter(search).dy).abs(),
          lessThan(2),
        );
        expect(
          (tester.getCenter(search).dy - tester.getCenter(filter).dy).abs(),
          lessThan(2),
        );
        expect(
          (tester.getCenter(heading).dy - tester.getCenter(search).dy).abs(),
          lessThan(18),
        );
        expect(tester.getSize(find.byType(ChapterTools)).height, lessThan(72));
        await tester.tap(more);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Jump to first unread'));
        await tester.pumpAndSettle();
        expect(calls, ['unread']);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('filter, sort and display fit a narrow phone with large text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    ChapterViewChoice? result;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.6)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async =>
                  result = await chapterOptions(context, const ChapterView()),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await press(tester, find.text('Open'));
    await press(tester, find.text('Unread'));
    await press(tester, find.text('Sort'));
    await press(tester, find.text('Descending'));
    await press(tester, find.text('Display'));
    await press(tester, find.text('Chapter Number'));
    await press(tester, find.text('Done'));
    expect(result!.action, ChapterViewAction.apply);
    expect(result!.view.filters, {ChapterFilter.unread: true});
    expect(result!.view.descending, isTrue);
    expect(result!.view.numbersOnly, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'range dialog refuses invalid numbers and returns original ordinals',
    (tester) async {
      List<int>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async =>
                    result = await chooseChapterRange(context, 5, next: false),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await press(tester, find.text('Open'));
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, '3');
      await tester.enterText(fields.last, '2');
      await tester.pumpAndSettle();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(fields.last, '5');
      await tester.pumpAndSettle();
      await press(tester, find.text('Download'));
      expect(result, [2, 3, 4]);
    },
  );
}
