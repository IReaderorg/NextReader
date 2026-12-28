import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/features/reader/presentation/preferences_sheet.dart';
import 'package:omnira/features/translation/data/settings_store.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'translation/test_settings_store.dart';
import 'reader/reader_controls.dart';

void main() {
  testWidgets(
    'reader replacements leave stored text unchanged and original remains accessible',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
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
      await tester.pumpWidget(Omnira(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open last chapter').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('The last boat'), findsOneWidget);
      expect((await library.read(book.id, 0)).text, contains('The last ferry'));
      await openReaderOverflow(tester);
      await tapReaderAction(tester, 'Show original');
      expect(find.textContaining('The last ferry'), findsOneWidget);
      final labels = tester.element(find.textContaining('The last ferry')).l10n;
      tester.semantics.tap(find.semantics.byLabel(labels.bookPreferences));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.general));
      await tester.pumpAndSettle();
      final list = find
          .descendant(
            of: find.byType(PreferencesSheet),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          )
          .first;
      // The collapsed card shows the action's title as a subtitle.
      for (final label in [labels.advanced, labels.translationManage]) {
        final item = find.text(label);
        await tester.scrollUntilVisible(item, 220, scrollable: list);
        await tester.pumpAndSettle();
        await tester.tap(item.hitTestable());
        await tester.pumpAndSettle();
      }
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
