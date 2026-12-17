import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'the shared controls publish one override on release and update both readers',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settings,
                builder: (context, _) => settings.typeControls,
              ),
            ),
          ),
        ),
      );
      expect(settings.paragraphSpace, 10);
      final gap = tester.widget<Slider>(
        find.byKey(const Key('reader-paragraph-space')),
      );
      gap.onChanged!(15);
      await tester.pump();
      expect(settings.paragraphSpace, 10);
      gap.onChangeEnd!(15);
      await tester.pumpAndSettle();
      expect(ReadingPreferences(store).paragraphSpace, 15);
      final weight = tester.widget<Slider>(
        find.byKey(const Key('reader-font-weight')),
      );
      weight.onChanged!(700);
      weight.onChangeEnd!(700);
      await tester.pumpAndSettle();
      expect(ReadingPreferences(store).prose.fontWeight, FontWeight.w700);
      final reset = find.byKey(const Key('reader-type-reset'));
      await tester.ensureVisible(reset);
      await tester.pumpAndSettle();
      await tester.tap(reset);
      await tester.pumpAndSettle();
      await settings.update(size: 28);
      await tester.pumpAndSettle();
      expect(settings.paragraphSpace, 14);
      expect(settings.prose.fontWeight, FontWeight.w400);
      expect(tester.takeException(), isNull);
    },
  );
}
