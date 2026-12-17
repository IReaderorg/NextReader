import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';

import 'fixtures.dart';

void main() {
  testWidgets(
    'preselected publisher review checks index identity and does not auto-install',
    (tester) async {
      final repo = Uri.parse('https://publisher.example.org/index.json');
      final result = (origin: repo, batch: decodeSources(sourceJson));
      Future<void> open(Uri selected) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AddSourcePage(
              key: ValueKey(selected),
              repository: selected,
              initialPreview: result,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await open(repo);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      expect(find.text('Review sources'), findsOneWidget);
      await open(repo.resolve('other.json'));
      expect(find.byType(CheckboxListTile), findsNothing);
      expect(find.text('Add source'), findsOneWidget);
    },
  );
}
