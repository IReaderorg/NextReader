import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/features/library/presentation/shelf.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Shelf query filters and sorts a 1,000-book preview', () async {
    final books = [
      for (var i = 0; i < 1000; i++)
        Book(
          id: i + 1,
          title: 'Chronicle Volume ${i.toString().padLeft(4, '0')}',
          author: 'Author ${i % 20}',
          count: 10 + (i % 90),
          chapter: i % 5,
          progress: (i % 100) / 100.0,
          lastRead: (i + 1) * 1000.0,
          downloaded: i.isEven ? 5 : 0,
          favorite: i % 3 == 0,
        ),
    ];

    final library = PreviewLibrary.fromBooks(books);
    final sw = Stopwatch()..start();
    final sorted = (await library.queryShelf(
      ShelfView(
        order: ShelfOrder.lastRead,
        ascending: false,
        filters: const {ShelfRule.started: true, ShelfRule.downloaded: true},
      ),
      search: '050',
    )).items;
    sw.stop();

    expect(sorted, isNotEmpty);
    expect(sorted.every((b) => b.title.contains('050')), isTrue);
    expect(sw.elapsedMilliseconds, lessThan(250));
  });

  testWidgets(
    'LibraryShelf renders and scrolls 10,000 virtualized books without jank',
    (tester) async {
      final books = [
        for (var i = 0; i < 10000; i++)
          Book(
            id: i + 1,
            title: 'Volume ${i.toString().padLeft(4, '0')}',
            author: 'Author ${i % 15}',
            count: 25,
            chapter: i % 25,
            progress: 0.4,
            lastRead: (1000000 - i).toDouble(),
          ),
      ];
      final prefs = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(prefs);
      addTearDown(settings.dispose);

      final buildSw = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: LibraryShelf(
              library: PreviewLibrary.fromBooks(books),
              settings: settings,
              open: (_, _) async {},
              onImport: () {},
              onRefresh: () async {},
              onSources: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      buildSw.stop();

      expect(find.text('Volume 0000'), findsOneWidget);
      expect(buildSw.elapsedMilliseconds, lessThan(5000));

      await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
