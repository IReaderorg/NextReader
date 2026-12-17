import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('switch app language from More and retain RTL across restarts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final app = NextReader(library: PreviewLibrary(), preferences: prefs);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('App Language'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'fa');
    await tester.pumpAndSettle();
    await tester.tap(find.text('فارسی').first);
    await tester.pumpAndSettle();
    expect(find.text('کتابخانه'), findsWidgets);
    expect(ReadingPreferences(prefs).languageTag, 'fa');
    expect(find.text('تنظیمات'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.text('تنظیمات'))),
      TextDirection.rtl,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.text('کتابخانه'), findsAtLeastNWidgets(2));
    await tester.tap(find.text('منابع').last);
    await tester.pumpAndSettle();
    expect(find.text('منابع'), findsAtLeastNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
