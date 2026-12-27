import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/activity_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';

class _History extends PreviewLibrary implements HistorySelectionRepository {
  _History() : super(empty: true);
  final entries = <ChapterActivity>[];
  final removed = <ChapterActivity>[];
  bool? grouped;

  @override
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  }) async {
    final query = filter.search?.toLowerCase() ?? '';
    return entries
        .where((entry) => entry.title.toLowerCase().contains(query))
        .skip(offset)
        .take(limit)
        .toList();
  }

  @override
  Future<void> removeHistorySelected(
    List<ChapterActivity> entries, {
    required bool byBook,
  }) async {
    grouped = byBook;
    removed.addAll(entries);
    this.entries.removeWhere(entries.contains);
  }
}

void main() {
  testWidgets(
    'cancelling selected history removal keeps the selection and exact visit',
    (tester) async {
      final library = _History();
      final book = await library.saveBook('Field journal', 'Writer', [
        (title: 'North', text: 'First path'),
        (title: 'South', text: 'Second path'),
      ]);
      final time = DateTime.now().millisecondsSinceEpoch / 1000;
      for (final (index, label) in ['North', 'South'].indexed) {
        library.entries.add((
          bookId: book.id,
          index: index,
          title: label,
          time: time - index * 60,
          available: true,
          wasRead: false,
        ));
      }
      final original = library.entries.first;
      var changes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActivityPage(
              history: true,
              library: library,
              books: [book],
              open: (_, _) async => fail('Selection should not navigate'),
              onChanged: () => changes++,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(ActivityPage)).l10n;
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tester.longPress(find.text('North'));
      await tester.pumpAndSettle();
      await tap(s.activitySelectHistory);
      await tap(s.activityDeleteSelected);
      expect(find.text(s.activityDeleteVisitsDetail), findsOneWidget);
      await tap(s.cancel);
      expect(library.removed, isEmpty);
      expect(changes, 0);
      await tap(s.activityDeleteSelected);
      await tap(s.clear);
      expect(library.grouped, isFalse);
      expect(library.removed, [original]);
      expect(changes, 1);
      expect(find.text('North'), findsNothing);
      expect(find.text('South'), findsOneWidget);
    },
  );

  testWidgets(
    'cancel keeps both filtered visits and exiting selection restores search',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 872);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final library = _History();
      const titles = ['North trail', 'Harbor', 'East trail', 'West trail'];
      final book = await library.saveBook('Field journal', 'Writer', [
        for (final title in titles) (title: title, text: 'A path'),
      ]);
      final time = DateTime(2025, 1, 15, 12).millisecondsSinceEpoch / 1000;
      for (final (index, title) in titles.indexed) {
        library.entries.add((
          bookId: book.id,
          index: index,
          title: title,
          time: time - index * 60,
          available: true,
          wasRead: false,
        ));
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActivityPage(
              history: true,
              library: library,
              books: [book],
              open: (_, _) async => fail('Selection should not navigate'),
              onChanged: () => fail('Cancellation should not change history'),
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(ActivityPage)).l10n;
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip(s.search));
      expect(find.text('Harbor'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'trail');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Harbor'), findsNothing);

      await tester.longPress(find.text('North trail'));
      await tester.pumpAndSettle();
      await tap(find.text(s.activitySelectHistory));
      await tap(find.text('West trail'));
      await tap(find.text(s.activityDeleteSelected));
      expect(find.text(s.activityDeleteVisitsDetail), findsOneWidget);
      await tap(find.text(s.cancel));
      expect(library.removed, isEmpty);
      for (final index in [0, 2, 3]) {
        final checkbox = find.descendant(
          of: find.byKey(ValueKey((book.id, index))),
          matching: find.byType(Checkbox),
        );
        expect(tester.widget<Checkbox>(checkbox).value, index != 2);
      }

      await tap(find.byTooltip(s.deselectAll));
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'trail');
      expect(find.text('North trail'), findsOneWidget);
      expect(find.text('West trail'), findsOneWidget);
      expect(find.text('Harbor'), findsNothing);
    },
  );
}
