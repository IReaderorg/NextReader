import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

void main() {
  testWidgets(
    'language picker uses native labels, a system reset and RTL under scaled text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final language = ValueNotifier('en');
      addTearDown(language.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder<String>(
          valueListenable: language,
          builder: (context, tag, _) => MaterialApp(
            locale: AppStrings.localeFor(tag),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            localeListResolutionCallback: AppStrings.resolve,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  key: const ValueKey('change-language'),
                  onPressed: () => showLanguagePicker(
                    context,
                    selected: tag,
                    onSelected: (value) {
                      language.value = value;
                    },
                  ),
                  child: Text(context.l10n.library),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final open = find.byKey(const ValueKey('change-language'));
      expect(find.text('Library'), findsOneWidget);
      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'fa');
      await tester.pumpAndSettle();
      final persian = find.text('فارسی');
      await tester.ensureVisible(persian);
      await tester.tap(persian);
      await tester.pumpAndSettle();
      expect(language.value, 'fa');
      expect(find.text('کتابخانه'), findsOneWidget);
      expect(Directionality.of(tester.element(open)), TextDirection.rtl);
      await tester.tap(open);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.language_rounded));
      await tester.pumpAndSettle();
      expect(language.value, '');
      expect(find.text('Library'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
