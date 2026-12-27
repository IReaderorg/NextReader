import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/features/library/presentation/library_options.dart';
import 'package:nextreader/features/preferences/presentation/library_display.dart';
import 'package:nextreader/settings.dart';

void main() {
  test(
    'old column setting applies to both orientations until changed',
    () async {
      SharedPreferences.setMockInitialValues({'columns': 0});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      expect(settings.columnsFor(Orientation.portrait), 0);
      expect(settings.columnsFor(Orientation.landscape), 0);
      await settings.update(columns: 3);
      final next = ReadingPreferences(store);
      addTearDown(next.dispose);
      expect(next.columnsFor(Orientation.portrait), 3);
      expect(next.columnsFor(Orientation.landscape), 0);
      await next.update(landscapeColumns: 6);
      final again = ReadingPreferences(store);
      addTearDown(again.dispose);
      expect(again.columnsFor(Orientation.portrait), 3);
      expect(again.columnsFor(Orientation.landscape), 6);
    },
  );
  testWidgets(
    'Display stages layout and columns until Apply and keeps filter and sort',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final original = ShelfView(
        filters: {ShelfRule.unread: true, ShelfRule.downloaded: false},
        order: ShelfOrder.author,
      );
      ShelfView? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showModalBottomSheet<ShelfView>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) =>
                        LibraryOptionsSheet(view: original, settings: settings),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Display'));
      await tester.pumpAndSettle();
      expect(find.byType(LibraryDisplayControls), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      await tester.tap(find.text('List Layout'));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);
      await tester.tap(find.text('Comfortable Grid'));
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(4);
      slider.onChangeEnd!(4);
      await tester.pumpAndSettle();
      expect(find.text('4'), findsOneWidget);
      expect(settings.layout, ShelfLayout.compact);
      expect(settings.columns, 3);
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(result?.filters, original.filters);
      expect(result?.order, original.order);
      expect(settings.layout, ShelfLayout.comfortable);
      expect(settings.columns, 4);
      expect(settings.landscapeColumns, 5);
    },
  );

  testWidgets(
    'orientation menu has its own target outside the layout choices',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      ShelfLayout? changed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryDisplayControls(
              layout: ShelfLayout.comfortable,
              columns: 2,
              landscapeColumns: 4,
              onLayoutChanged: (layout) => changed = layout,
              onColumnsChanged: (_) {},
              onLandscapeColumnsChanged: (_) {},
            ),
          ),
        ),
      );
      final menu = find.byType(PopupMenuButton<Orientation>);
      final target = tester.getSemantics(find.text('Portrait'));
      expect(target.label, 'Portrait');
      expect(target.rect.size, tester.getSize(menu));
      await tester.tap(menu);
      await tester.pumpAndSettle();
      final landscape = find.widgetWithText(
        CheckedPopupMenuItem<Orientation>,
        'Landscape',
      );
      await tester.tap(landscape);
      await tester.pumpAndSettle();
      expect(changed, isNull);
      expect(find.text('4'), findsOneWidget);
      expect(tester.getSemantics(find.text('Landscape')).label, 'Landscape');
    },
  );

  testWidgets('shelf filters follow the active locale', (tester) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(
          body: LibraryOptionsSheet(settings: settings, view: ShelfView()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Lectura finalizada'), findsOneWidget);
    expect(find.text('Lectura iniciada'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('Lectura finalizada')).semanticsLabel,
      'Lectura finalizada, Mostrar todo',
    );
    await tester.tap(find.text('Lectura finalizada'));
    await tester.pumpAndSettle();
    expect(find.text('Mostrar solo'), findsOneWidget);
    expect(find.text('Show only'), findsNothing);
  });
}
