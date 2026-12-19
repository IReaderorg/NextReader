import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

Widget localizedFeature(
  Widget home, {
  String language = 'es',
  double scale = 1,
}) => MaterialApp(
  locale: Locale(language),
  localizationsDelegates: AppStrings.delegates,
  supportedLocales: AppStrings.supportedLocales,
  localeListResolutionCallback: AppStrings.resolve,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: home,
);

Future<void> tapVisible(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}
