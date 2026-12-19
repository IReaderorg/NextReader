import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/shelf/shelf_view.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/features/library/presentation/library_options.dart';
import 'package:nextreader/features/preferences/presentation/library_display.dart';
import 'package:nextreader/settings.dart';

void main() {
  testWidgets(
    'Display stages layout and columns until Apply and keeps filter and sort',
    (tester) async {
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
      expect(find.text('Columns · Auto'), findsOneWidget);
      await tester.tap(find.text('List Layout'));
      await tester.pumpAndSettle();
      expect(find.byType(Slider), findsNothing);
      await tester.tap(find.text('Comfortable Grid'));
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(4);
      slider.onChangeEnd!(4);
      await tester.pumpAndSettle();
      expect(find.text('Columns · 4'), findsOneWidget);
      expect(settings.layout, ShelfLayout.compact);
      expect(settings.columns, 0);
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(result?.filters, original.filters);
      expect(result?.order, original.order);
      expect(settings.layout, ShelfLayout.comfortable);
      expect(settings.columns, 4);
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
    expect(find.text('Mostrar todo'), findsWidgets);
    await tester.tap(find.text('Lectura finalizada'));
    await tester.pumpAndSettle();
    expect(find.text('Mostrar solo'), findsOneWidget);
    expect(find.text('Show only'), findsNothing);
  });
}
