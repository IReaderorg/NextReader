import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/presentation/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.first);
    await tester.pumpAndSettle();
    await tester.tap(finder.first);
    await tester.pumpAndSettle();
  }

  for (final width in [320.0, 1080.0]) {
    testWidgets('manage book and global terms at width $width', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = SettingsStore();
      await tester.pumpWidget(
        MaterialApp(
          theme: width > 600 ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => Directionality(
            textDirection: width > 600 ? TextDirection.rtl : TextDirection.ltr,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.7)),
              child: child!,
            ),
          ),
          home: TranslationSettingsPage(
            repository: store,
            bookId: 6,
            bookTitle: 'A long road',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Text replacements'));
      await tap(tester, find.byTooltip('Add replacement'));
      await tester.enterText(find.byKey(const ValueKey('rule-source')), 'Old');
      await tester.enterText(find.byKey(const ValueKey('rule-target')), 'New');
      await tap(tester, find.text('Save'));
      expect((await store.load()).rules.apply('Old', bookId: 6), 'New');
      expect((await store.load()).rules.apply('Old', bookId: 7), 'Old');
      await tap(tester, find.byType(Switch));
      expect((await store.load()).rules.apply('Old', bookId: 6), 'Old');
      await tap(tester, find.text('All books'));
      expect(find.byType(Switch), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Glossary'));
      await tap(tester, find.text('All books'));
      await tap(tester, find.byTooltip('Add term'));
      await tester.enterText(find.byKey(const ValueKey('rule-source')), 'Yun');
      await tester.enterText(
        find.byKey(const ValueKey('rule-target')),
        'Cloud',
      );
      await tap(tester, find.text('Save'));
      final item = (await store.load()).rules.entries.last;
      expect(item.kind, RuleKind.glossary);
      expect(item.bookId, isNull);
      await tap(tester, find.text('Yun'));
      await tap(tester, find.text('Delete'));
      await tap(tester, find.text('Remove'));
      expect((await store.load()).rules.entries.length, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'saving translation configuration does not need an API key or content',
    (tester) async {
      final store = SettingsStore();
      await tester.pumpWidget(
        MaterialApp(home: TranslationSettingsPage(repository: store)),
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text('Translation server'));
      final address = find.byKey(const ValueKey('server-url'));
      await tester.enterText(address, 'http://remote.test');
      await tap(tester, find.text('Save'));
      expect((await store.load()).server, isNull);
      await tester.enterText(address, 'https://server.test');
      await tap(tester, find.text('Save'));
      expect((await store.load()).server!.endpoint.host, 'server.test');
      expect(tester.takeException(), isNull);
    },
  );
}
