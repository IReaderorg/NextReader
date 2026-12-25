import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The page scrolls vertically and contains its own horizontal theme strips.
Finder get appearanceList => find.byWidgetPredicate(
  (widget) => widget is ListView && widget.scrollDirection == Axis.vertical,
);

Future<void> revealAppearance(
  WidgetTester tester,
  Finder control, {
  bool reverse = false,
}) async {
  if (control.evaluate().isEmpty) {
    await tester.dragUntilVisible(
      control,
      appearanceList,
      Offset(0, reverse ? 240 : -240),
    );
    await tester.pumpAndSettle();
  }
  await Scrollable.ensureVisible(tester.element(control), alignment: .5);
  await tester.pumpAndSettle();
}

Future<void> openAppearanceColor(
  WidgetTester tester,
  String key, {
  bool reverse = false,
}) async {
  final row = find.byKey(Key(key));
  await revealAppearance(tester, row, reverse: reverse);
  await tester.tap(row);
  await tester.pumpAndSettle();
  expect(find.byType(BottomSheet), findsOneWidget);
}
