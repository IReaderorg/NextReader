import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';
import 'package:nextreader/features/sources/source_services.dart';

import 'port_fixtures.dart';
import 'extension_fixtures.dart';

void main() {
  testWidgets('choosing a preset edits the URL and waits for Review', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AddSourcePage()));
    await tester.tap(find.text('IReader'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(
      field.controller!.text,
      'https://raw.githubusercontent.com/IReaderorg/IReader-extensions/repov2/index.min.json',
    );
    await tester.tap(find.text('LNReader'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, endsWith('/repo/plugins/plugins.min.json'));
    expect(find.text('Review'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Review sources'), findsNothing);
  });
  testWidgets(
    'review an IReader index and install only the selected local port',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (_) => const AddSourcePage(),
                  ),
                ),
                child: const Text('Start'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        '[$drama,$glace,$nativeIndexEntry]',
      );
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsNWidgets(2));
      expect(find.textContaining('v2.3'), findsOneWidget);
      expect(find.textContaining('v2.2'), findsOneWidget);
      expect(find.text('1 extension · Preview only'), findsOneWidget);
      await tester.tap(find.text('MyDramaNovel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(sourceRegistry.entries.single.source.id, '6394637986413384415');
      final saved = (await sourceRegistry.repository.load()).single.source;
      expect(saved.name, 'MyDramaNovel');
      expect(saved.base.host, 'mydramanovel.com');
    },
  );
}
