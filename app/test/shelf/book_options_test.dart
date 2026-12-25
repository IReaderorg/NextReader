import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/presentation/book_options.dart';
import 'package:nextreader/l10n/app_strings.dart';

void main() {
  testWidgets(
    'book and chapter options keep the same tri-state semantics, tabs and actions',
    (tester) async {
      bool? value;
      var applied = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, rebuild) => BookOptions(
                filters: [
                  BookFilterTile(
                    title: 'Unread',
                    state: value,
                    onTap: () => rebuild(() {
                      value = switch (value) {
                        null => true,
                        true => false,
                        false => null,
                      };
                    }),
                  ),
                ],
                sorting: [
                  BookChoiceTile(title: 'Title', selected: true, onTap: () {}),
                ],
                display: const [Text('Grid')],
                onReset: () => rebuild(() => value = null),
                applyLabel: 'Apply',
                onApply: () => applied = true,
              ),
            ),
          ),
        ),
      );
      expect(
        find.byIcon(Icons.check_box_outline_blank_rounded),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.text('Unread')).semanticsLabel,
        'Unread, Show all',
      );
      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(find.text('Show only'), findsOneWidget);
      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(find.text('Hide'), findsOneWidget);
      await tester.tap(find.text('Sort'));
      await tester.pumpAndSettle();
      expect(find.text('Title'), findsOneWidget);
      await tester.tap(find.text('Display'));
      await tester.pumpAndSettle();
      expect(find.text('Grid'), findsOneWidget);
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(value, isNull);
      await tester.tap(find.text('Apply'));
      expect(applied, isTrue);
    },
  );

  testWidgets('options tabs keep a full touch target at narrow widths', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BookOptions(
            filters: const [],
            sorting: const [],
            display: const [],
            onReset: () {},
            onApply: () {},
            applyLabel: 'Apply',
          ),
        ),
      ),
    );
    expect(find.byType(Tab), findsNWidgets(3));
    for (final tab in find.byType(Tab).evaluate()) {
      expect(tab.size!.height, greaterThanOrEqualTo(Space.target));
    }
  });

  testWidgets('RTL options follow motion changes and retain the current tab', (
    tester,
  ) async {
    final reduced = ValueNotifier(false);
    addTearDown(reduced.dispose);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('fa'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: ValueListenableBuilder<bool>(
          valueListenable: reduced,
          builder: (context, value, _) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: value,
              textScaler: const TextScaler.linear(1.6),
            ),
            child: Scaffold(
              body: BookOptions(
                filters: const [Text('Unread')],
                sorting: const [Text('Title')],
                display: const [Text('Columns')],
                onReset: () {},
                onApply: () {},
                applyLabel: 'Apply',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(BookOptions));
    expect(Directionality.of(context), TextDirection.rtl);
    final labels = context.l10n;
    await tester.fling(find.byType(TabBarView), const Offset(550, 0), 1600);
    await tester.pumpAndSettle();
    expect(find.text('Title').hitTestable(), findsOneWidget);
    reduced.value = true;
    await tester.pump();
    expect(find.text('Title').hitTestable(), findsOneWidget);
    await tester.tap(find.text(labels.display));
    await tester.pump();
    expect(find.text('Columns').hitTestable(), findsOneWidget);
    await tester.drag(find.byType(TabBarView), const Offset(-550, 0));
    await tester.pumpAndSettle();
    expect(find.text('Columns').hitTestable(), findsOneWidget);
    await tester.tap(find.text(labels.filter));
    await tester.pump();
    expect(find.text('Unread').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
