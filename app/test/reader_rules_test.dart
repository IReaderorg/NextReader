import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'translation/test_settings_store.dart';
import 'reader/reader_controls.dart';

void main() {
  testWidgets(
    'reader replacements leave stored text unchanged and original remains accessible',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final library = PreviewLibrary(empty: true);
      final book = await library.importBook();
      final store = testReadingSettings! as TestSettingsStore;
      store.prepare = (id, text, {required glossary}) async {
        expect(id, book.id);
        expect(glossary, isFalse);
        return text.replaceAll('ferry', 'boat');
      };
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open last chapter').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('The last boat'), findsOneWidget);
      expect((await library.read(book.id, 0)).text, contains('The last ferry'));
      await openReaderOverflow(tester);
      await tester.tap(find.text('Show original'));
      await tester.pumpAndSettle();
      expect(find.textContaining('The last ferry'), findsOneWidget);
      await openReaderOverflow(tester);
      await tester.tap(find.text('Text & translation'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Tab, 'Glossary'), findsOneWidget);
      final cleanup = find.widgetWithText(Tab, 'Text Cleanup');
      await tester.ensureVisible(cleanup);
      await tester.pumpAndSettle();
      await tester.tap(cleanup);
      await tester.pumpAndSettle();
      final add = find.text('Add replacement');
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      expect(add.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
