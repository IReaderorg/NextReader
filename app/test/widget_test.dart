import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/preview.dart';

import 'support/category_rules_fixture.dart';

void main() {
  testWidgets(
    'empty library on a compact phone can import and open a real chapter',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final library = PreviewLibrary(empty: true);
      final services = AppServices.create(
        categoryRules: CategoryRulesFixture(library),
      );
      addTearDown(services.dispose);
      await tester.pumpWidget(NextReader(library: library, services: services));
      await tester.pumpAndSettle();
      expect(find.text('The Night Ferry'), findsNothing);
      await tester.tap(find.text('Import a file'));
      await tester.pumpAndSettle();
      expect(find.text('Summary'), findsOneWidget);
      await tester.tap(find.text('The Night Ferry').first);
      await tester.pumpAndSettle();
      expect(find.text('Summary'), findsNothing);
      await tester.ensureVisible(find.text('Start reading'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start reading'));
      await tester.pumpAndSettle();
      expect(find.textContaining('The last ferry'), findsOneWidget);
      expect(find.text('Summary'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Continue Reading'), findsWidgets);
    },
  );
}
