import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/preferences/presentation/reader_controls.dart';

void main() {
  testWidgets(
    'palette rows build lazily and report only the chosen presets',
    (tester) async {
      final changes = <Palette>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppearanceChoices(
              value: Palette.system,
              onChanged: (v) async => changes.add(v),
            ),
          ),
        ),
      );
      expect(find.byType(ChoiceChip).evaluate().length, lessThan(Palette.values.length));
      expect(find.text('Tachiyomi Light'), findsOneWidget);
      expect(find.text('Tachiyomi Dark'), findsOneWidget);
      expect(find.text('Golden Empire Dark'), findsNothing);
      await tester.tap(find.text('OLED'));
      await tester.pumpAndSettle();
      expect(changes, [Palette.oled]);
      await tester.scrollUntilVisible(
        find.text('Golden Empire Dark'),
        400,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Golden Empire Dark'));
      await tester.pumpAndSettle();
      expect(changes, [Palette.oled, Palette.goldenEmpireDark]);
    },
  );

  testWidgets(
    'type controls keep a responsive local slider and persist once per completed adjustment',
    (tester) async {
      final sizes = <double>[];
      bool? toggled;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderTypeControls(
              size: 20,
              leading: 1.55,
              serif: true,
              prose: const TextStyle(fontFamily: 'Lora', fontSize: 20),
              onChanged: ({double? size, double? leading, bool? serif}) async {
                if (size != null) sizes.add(size);
                if (serif != null) toggled = serif;
              },
            ),
          ),
        ),
      );
      final slider = tester.widget<Slider>(find.byType(Slider).first);
      slider.onChanged!(21);
      slider.onChanged!(24);
      await tester.pump();
      expect(tester.widget<Slider>(find.byType(Slider).first).value, 24);
      expect(sizes, isEmpty);
      slider.onChangeEnd!(24);
      await tester.pumpAndSettle();
      expect(sizes, [24]);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(toggled, isFalse);
    },
  );
}
