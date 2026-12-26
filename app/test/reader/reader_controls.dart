import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/preferences/presentation/reader_controls.dart'
    show PaletteChips;
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';

/// The chapter slider and the within-chapter slider share the same space.
Future<Slider> readerProgressSlider(WidgetTester tester) async {
  final chapter = find.byKey(const Key('reader-chapter-slider'));
  if (chapter.evaluate().isNotEmpty) {
    final labels = tester.element(chapter).l10n;
    await tester.tap(find.byTooltip(labels.readerSeekText));
    await tester.pumpAndSettle();
  }
  return tester.widget<Slider>(find.byKey(const Key('reader-progress')));
}

double currentReaderProgress(WidgetTester tester) => tester
    .widget<ReaderNavigationBar>(find.byType(ReaderNavigationBar))
    .progress
    .value;

Future<void> openReaderOverflow(WidgetTester tester) async {
  final bar = find.byType(ReaderTopBar);
  final labels = tester.element(bar).l10n;
  await tester.tap(
    find.descendant(of: bar, matching: find.byTooltip(labels.readerActions)),
  );
  await tester.pumpAndSettle();
  expect(find.byType(ReaderActionSheet), findsOneWidget);
}

Future<void> reloadReaderChapter(WidgetTester tester) async {
  await openReaderOverflow(tester);
  final labels = tester.element(find.byType(ReaderActionSheet)).l10n;
  await tapReaderAction(tester, labels.readerReloadChapter);
}

Future<void> tapReaderAction(WidgetTester tester, String label) async {
  final sheet = find.byType(ReaderActionSheet);
  final action = find.descendant(of: sheet, matching: find.text(label));
  await tester.scrollUntilVisible(
    action,
    160,
    scrollable: find.descendant(
      of: sheet,
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(action);
  await tester.pumpAndSettle();
}

Future<void> showReaderPreset(
  WidgetTester tester,
  String id, {
  bool reverse = false,
}) async {
  final list = find.byWidgetPredicate(
    (widget) => widget is ListView && widget.scrollDirection == Axis.horizontal,
  );
  final strip = find.descendant(of: list, matching: find.byType(Scrollable));
  await tester.scrollUntilVisible(
    find.byKey(Key('reader-preset-$id')),
    reverse ? -200 : 200,
    scrollable: strip,
  );
  await tester.pumpAndSettle();
}

Future<void> showClassicPalette(WidgetTester tester, Finder choice) async {
  final strip = find.byWidgetPredicate(
    (w) => w is PaletteChips && !w.reference,
  );
  await tester.scrollUntilVisible(
    strip,
    160,
    scrollable: find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .first,
  );
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    choice,
    180,
    scrollable: find.descendant(of: strip, matching: find.byType(Scrollable)),
  );
  await tester.pumpAndSettle();
  expect(choice.hitTestable(), findsOneWidget);
}
