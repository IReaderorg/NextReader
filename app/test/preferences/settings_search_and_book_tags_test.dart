import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/presentation/book_header.dart';
import 'package:nextreader/features/preferences/settings_page.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets('SettingsPage filters sections and entries by search query', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    final library = PreviewLibrary(empty: true);
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(
          settings: settings,
          library: library,
          onChanged: () {},
        ),
      ),
    );

    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Audio & Voice Studio'), findsOneWidget);
    expect(find.byTooltip('Search settings'), findsOneWidget);

    await tester.tap(find.byTooltip('Search settings'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'piper');
    await tester.pumpAndSettle();

    expect(find.text('Audio & Voice Studio'), findsOneWidget);
    expect(find.text('Appearance'), findsNothing);

    await tester.enterText(find.byType(TextField), 'no-such-setting-xyz');
    await tester.pumpAndSettle();

    expect(find.text('No matching settings'), findsOneWidget);

    await tester.tap(find.text('Clear search'));
    await tester.pumpAndSettle();

    expect(find.text('Appearance'), findsOneWidget);
    expect(find.text('Audio & Voice Studio'), findsOneWidget);
  });

  testWidgets('BookHeader shows custom status and BookTagChips expands +N', (
    tester,
  ) async {
    var managed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              BookHeader(
                title: 'Chronicles of the Dawn',
                author: 'A. Writer',
                source: 'FreeWebNovel',
                status: 'Reading',
                statusIcon: Icons.auto_stories_rounded,
                chapters: 42,
                read: 12,
                cover: (w) => SizedBox(width: w, height: w * 1.5),
              ),
              BookTagChips(
                title: 'Categories',
                tags: const [
                  'Fantasy',
                  'System',
                  'Adventure',
                  'Sci-Fi',
                  'Action',
                ],
                onManage: () => managed = true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Reading'), findsOneWidget);
    expect(find.text('Unknown'), findsNothing);
    expect(find.text('Fantasy'), findsOneWidget);
    expect(find.text('System'), findsOneWidget);
    expect(find.text('Adventure'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('Sci-Fi'), findsNothing);

    await tester.tap(find.text('+2'));
    await tester.pumpAndSettle();

    expect(find.text('Sci-Fi'), findsOneWidget);
    expect(find.text('Action'), findsOneWidget);
    expect(find.text('+2'), findsNothing);

    await tester.tap(find.byTooltip('Manage categories'));
    await tester.pumpAndSettle();
    expect(managed, isTrue);
  });
}
