import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      await SettingsStore().editRules(
        (rules) => rules.put(
          TextRule(
            id: 'cloud',
            source: 'ferry',
            target: 'boat',
            bookId: book.id,
            kind: RuleKind.replacement,
          ),
        ),
      );
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open last chapter').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('The last boat'), findsOneWidget);
      expect((await library.read(book.id, 0)).text, contains('The last ferry'));
      await tester.tap(find.byTooltip('Reader actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show original'));
      await tester.pumpAndSettle();
      expect(find.textContaining('The last ferry'), findsOneWidget);
      await tester.tap(find.byTooltip('Reader actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Text & translation'));
      await tester.pumpAndSettle();
      expect(find.text('Text replacements'), findsOneWidget);
      expect(find.text('Glossary'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
