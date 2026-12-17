import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';

import 'extension_fixtures.dart';
import 'fixtures.dart';

void main() {
  testWidgets(
    'read-only inventory can be searched and inspected at large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: child!,
            ),
          ),
          home: const AddSourcePage(),
        ),
      );
      await tester.enterText(
        find.byType(TextField),
        '[$nativeIndexEntry,$bundleIndexEntry,$lnReaderIndexEntry]',
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(find.text('Install'), findsNothing);
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.text('3 extensions · Preview only'), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -280));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'anf.net');
      await tester.pumpAndSettle();
      expect(find.text('NovelDex'), findsNothing);
      await tester.ensureVisible(find.text('AllNovelFull'));
      await tester.tap(find.text('AllNovelFull'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('1000861571064', findRichText: true),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 850));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Change source'));
      await tester.pumpAndSettle();
      expect(find.text('Review'), findsOneWidget);
    },
  );
  testWidgets('mixed review exposes only the supported install action', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AddSourcePage()));
    await tester.enterText(
      find.byType(TextField),
      '[$sourceJson,$nativeIndexEntry]',
    );
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(find.text('Install'), findsOneWidget);
    expect(find.text('1 extension · Preview only'), findsOneWidget);
    expect(find.text('NovelDex'), findsOneWidget);
  });
}
