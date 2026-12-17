import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/data/repositories/preferences.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/presentation/add_source_page.dart';
import 'package:nextreader/features/sources/repositories.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'opening the manager routes an exact saved index to the existing review form',
    (tester) async {
      const url = 'https://repo.example.org/first.json';
      SharedPreferences.setMockInitialValues({});
      await const RepositoryPreferences().save([
        RepositoryPin(name: 'Saved', url: url),
      ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showRepositories(context),
                child: const Text('Manage'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Manage'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open repository'));
      await tester.pumpAndSettle();
      final page = tester.widget<AddSourcePage>(find.byType(AddSourcePage));
      expect(page.repository.toString(), url);
      expect(page.initialPreview, isNull);
      expect(find.text(url), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
