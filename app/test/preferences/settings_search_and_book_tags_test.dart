import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/library/presentation/book_header.dart';
import 'package:nextreader/features/preferences/settings_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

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

  testWidgets('Arabic sort and badge names lead to Library and survive Back', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      localizedFeature(
        SettingsPage(
          settings: settings,
          library: PreviewLibrary(empty: true),
          onChanged: () {},
        ),
        language: 'ar',
        scale: 2,
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(SettingsPage)).l10n;
    await tapVisible(tester, find.byTooltip(s.searchSettings));
    final field = find.byType(TextField);
    final destination = find.byKey(ValueKey(s.library));
    for (final label in [s.shelfDateFetched, s.goToLastChapter]) {
      await tester.enterText(field, label);
      await tester.pumpAndSettle();
      expect(tester.widget<ActionTile>(destination).subtitle, label);
    }
    await tapVisible(tester, destination);
    expect(find.widgetWithText(AppBar, s.library), findsOneWidget);
    final badge = find.widgetWithText(SwitchListTile, s.goToLastChapter);
    await tester.scrollUntilVisible(
      badge,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(badge.hitTestable(), findsOneWidget);
    final back = find.byType(BackButton);
    expect(back.hitTestable(), findsOneWidget);
    final labels = MaterialLocalizations.of(tester.element(back));
    expect(
      find.byTooltip(labels.backButtonTooltip).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, s.library), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, s.goToLastChapter);
    expect(tester.widget<ActionTile>(destination).subtitle, s.goToLastChapter);
  });

  testWidgets('BookHeader shows saved status and BookTagChips expands +N', (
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
                savedPublicationStatus: 3,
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

    expect(find.text('Licensed'), findsOneWidget);
    expect(find.text('Unknown'), findsNothing);
    expect(find.text('Fantasy'), findsOneWidget);
    expect(find.text('System'), findsOneWidget);
    expect(find.text('Adventure'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('Sci-Fi'), findsNothing);

    await tester.tap(find.widgetWithText(ActionChip, '+2'));
    await tester.pumpAndSettle();

    expect(find.text('Sci-Fi'), findsOneWidget);
    expect(find.text('Action'), findsOneWidget);
    expect(find.text('+2'), findsNothing);

    await tester.tap(find.byTooltip('Manage categories'));
    await tester.pumpAndSettle();
    expect(managed, isTrue);
  });
}
