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
  }) async => entries.skip(offset).take(limit).toList();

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
}
