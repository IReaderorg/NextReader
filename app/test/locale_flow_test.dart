import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('UI fonts follow system changes and the explicit app language', (
    tester,
  ) async {
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearLocalesTestValue);
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.localesTestValue = const [Locale('xx'), Locale('zh', 'HK')];
    await tester.pumpWidget(Omnira(library: PreviewLibrary()));
    await tester.pumpAndSettle();
    final settings = tester
        .widget<ReadingScope>(find.byType(ReadingScope))
        .notifier!;

    void expectLanguage(Locale locale, String first) {
      final context = tester.element(find.byType(Navigator).first);
      expect(Localizations.localeOf(context), locale);
      final theme = Theme.of(context);
      const regional = {
        'Omnira UI JP',
        'Omnira UI KR',
        'Omnira UI SC',
        'Omnira UI TC',
      };
      for (final style in [
        theme.textTheme.bodyMedium!,
        theme.primaryTextTheme.titleLarge!,
        theme.appBarTheme.titleTextStyle!,
      ]) {
        final fonts = style.fontFamilyFallback ?? const [];
        expect(fonts.where(regional.contains).firstOrNull, first);
      }
    }

    expectLanguage(const Locale('zh', 'TW'), 'Omnira UI TC');
    platform.localesTestValue = const [Locale('zh', 'SG')];
    await tester.pumpAndSettle();
    expectLanguage(const Locale('zh', 'CN'), 'Omnira UI SC');
    await settings.update(languageTag: 'ja');
    await tester.pumpAndSettle();
    expectLanguage(const Locale('ja'), 'Omnira UI JP');
    platform.platformBrightnessTestValue = Brightness.dark;
    platform.localesTestValue = const [Locale('ko')];
    await tester.pumpAndSettle();
    expectLanguage(const Locale('ja'), 'Omnira UI JP');
    await settings.update(languageTag: '');
    await tester.pumpAndSettle();
    expectLanguage(const Locale('ko'), 'Omnira UI KR');
    expect(tester.takeException(), isNull);
  });

  testWidgets('switch app language from More and retain RTL across restarts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final app = Omnira(library: PreviewLibrary(), preferences: prefs);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    await tester.tap(find.text('More').last);
    await tester.pumpAndSettle();
    final language = find.text('App Language');
    await Scrollable.ensureVisible(tester.element(language), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(language.hitTestable());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'fa');
    await tester.pumpAndSettle();
    await tester.tap(find.text('فارسی').first);
    await tester.pumpAndSettle();
    expect(find.text('کتابخانه'), findsWidgets);
    expect(ReadingPreferences(prefs).languageTag, 'fa');
    expect(find.text('تنظیمات'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.text('تنظیمات'))),
      TextDirection.rtl,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.text('کتابخانه'), findsAtLeastNWidgets(2));
    await tester.tap(find.text('منابع').last);
    await tester.pumpAndSettle();
    expect(find.text('منابع'), findsOneWidget);
    expect(find.text('مرور'), findsOneWidget);
    expect(find.text('نصب‌شده‌ها'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.text('مرور'))),
      TextDirection.rtl,
    );
    expect(tester.takeException(), isNull);
  });
}
