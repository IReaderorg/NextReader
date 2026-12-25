import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';

import 'restored.dart';

void main() {
  testWidgets(
    'a restored book waits for the user to pick a source and review the matches',
    (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final library = Restored();
      final book = await library.importBook();
      await library.registry.install([library.source], null);
      addTearDown(library.service.dispose);
      await tester.pumpWidget(
        NextReader(library: library, downloads: library.service),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label, {bool tooltip = false}) async {
        final target = tooltip ? find.byTooltip(label) : find.text(label).last;
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(book.title);
      await tap('Migrate', tooltip: true);
      expect(find.textContaining('private.invalid'), findsNothing);
      expect(library.previews, 0);
      await tap('Online shelf');
      await tap('Find book');
      await tap('Waves');
      expect(library.previews, 1);
      expect(library.applied, isNull);
      await tap('Back');
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(library.applied, isNull);
      await tap('Migrate', tooltip: true);
      await tap('Online shelf');
      await tap('Find book');
      await tap('Waves');
      expect(find.textContaining('1 matched'), findsOneWidget);
      await tap('Spring');
      await tap('Summer');
      expect(library.previews, 3);
      await tap('Migrate');
      expect(library.applied, 'reviewed-1');
      expect(library.catalog.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
