import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_options.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_transfers.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_view.dart';

import 'fixtures.dart';

void main() {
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
