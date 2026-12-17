import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nextreader/features/sources/presentation/sources_page.dart';

import 'fixtures.dart';

void main() {
  testWidgets('review before installing a local source, then disable it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourcesPage(
            discover: false,
            onSave: (title, author, chapters) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add source'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, sourceJson);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Online shelf'), findsOneWidget);
    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(find.text('Online shelf'), findsOneWidget);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });
}
