import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_list.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/chapter_drawer.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../l10n/feature_locale.dart';

const _current = 92;

Future<({AppStrings labels, List<int?> results})> _open(
  WidgetTester tester, {
  String language = 'es',
}) async {
  await tester.binding.setSurfaceSize(const Size(340, 720));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final chapters = <ChapterInfo>[
    for (var index = 0; index < 174; index++)
      (
        title: index % 4 == 0 ? 'Echo' : 'Part ${index + 1}',
        available: true,
        wasRead: false,
        bookmarked: false,
        addedAt: 0,
        uploadedAtMs: null,
      ),
  ];
  final results = <int?>[];
  await tester.pumpWidget(
    localizedFeature(
      Scaffold(
        drawer: ChapterDrawer(
          chapters: chapters,
          current: _current,
          marks: List.generate(chapters.length, (i) => i == 172),
          onSelect: results.add,
        ),
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => Scaffold.of(context).openDrawer(),
            child: const Text('Open'),
          ),
        ),
      ),
      language: language,
      scale: 1.25,
    ),
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.text('Open'));
  expect(find.byKey(const ValueKey(_current)).hitTestable(), findsOneWidget);
  final labels = tester.element(find.byType(ChapterDrawer)).l10n;
  await tapVisible(tester, find.byTooltip(labels.searchChapters));
  return (labels: labels, results: results);
}

void main() {
  testWidgets('jump recenters the current duplicate after scrolling away', (
    tester,
  ) async {
    final picker = await _open(tester);
    final current = find.byKey(const ValueKey(_current)).hitTestable();
    await tester.drag(find.byType(ChapterList), const Offset(0, -870));
    await tester.pumpAndSettle();
    expect(current, findsNothing);
    await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
    expect(current, findsOneWidget);
    await tapVisible(tester, current);
    expect(picker.results, [_current]);
  });

  testWidgets(
    'jump in reversed search results retains the query and original ordinal',
    (tester) async {
      final picker = await _open(tester, language: 'ar');
      final field = find.byType(TextField);
      await tester.enterText(field, ' eCHo ');
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.byTooltip(picker.labels.reverseChapterOrder),
      );
      final current = find.byKey(const ValueKey(_current)).hitTestable();
      expect(current, findsNothing);
      await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
      expect(current, findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        ' eCHo ',
      );
      final next = find.text(picker.labels.formatNumber(_current - 4 + 1));
      expect(next.hitTestable(), findsOneWidget);
      await tapVisible(tester, next);
      expect(picker.results, [_current - 4]);
    },
  );

  testWidgets(
    'jump clears a search that hides the current chapter, without dropping reverse order',
    (tester) async {
      final picker = await _open(tester);
      final field = find.byType(TextField);
      await tester.enterText(field, 'absent');
      await tester.pumpAndSettle();
      expect(find.text(picker.labels.noMatchesFound), findsOneWidget);
      await tapVisible(
        tester,
        find.byTooltip(picker.labels.reverseChapterOrder),
      );
      await tapVisible(tester, find.byTooltip(picker.labels.bookJump));
      final current = find.byKey(const ValueKey(_current)).hitTestable();
      expect(current, findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      expect(
        tester.getCenter(find.text('Part 92')).dy,
        greaterThan(tester.getCenter(current).dy),
      );
      await tapVisible(tester, find.text('Part 92'));
      expect(picker.results, [_current - 1]);
    },
  );

  testWidgets(
    'reversed search opens the bookmarked duplicate by source ordinal',
    (tester) async {
      final picker = await _open(tester);
      await tester.enterText(find.byType(TextField), 'Echo');
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.byTooltip(picker.labels.reverseChapterOrder),
      );
      final marked = find.ancestor(
        of: find.byIcon(Icons.bookmark_rounded),
        matching: find.byType(ListTile),
      );
      expect(
        find.descendant(of: marked, matching: find.text('173')),
        findsOneWidget,
      );
      await tapVisible(tester, marked);
      expect(picker.results, [172]);
    },
  );

  testWidgets(
    'a held tap cannot open the duplicate that replaced its row after reversal',
    (tester) async {
      final picker = await _open(tester);
      await tester.enterText(find.byType(TextField), 'Echo');
      await tester.pumpAndSettle();
      final touch = await tester.startGesture(tester.getCenter(find.text('1')));
      await tester.pump();
      await tester.tap(find.byTooltip(picker.labels.reverseChapterOrder));
      await tester.pump();
      expect(find.text('173').hitTestable(), findsOneWidget);
      await touch.up();
      await tester.pumpAndSettle();
      expect(picker.results, isEmpty);
      await tapVisible(tester, find.text('173'));
      expect(picker.results, [172]);
    },
  );
}
