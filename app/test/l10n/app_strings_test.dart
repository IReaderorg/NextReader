import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('resolves scripts, region aliases, and device fallback', () {
    final supported = AppStrings.supportedLocales;
    expect(AppStrings.localeFor(''), isNull);
    expect(AppStrings.localeFor('in'), const Locale('id'));
    expect(AppStrings.localeFor('zh_Hant'), const Locale('zh', 'TW'));
    expect(
      AppStrings.resolve([const Locale('zh', 'HK')], supported),
      const Locale('zh', 'TW'),
    );
    expect(
      AppStrings.resolve([const Locale('zh', 'SG')], supported),
      const Locale('zh', 'CN'),
    );
    expect(
      AppStrings.resolve([
        const Locale('zz'),
        const Locale('fa', 'IR'),
      ], supported),
      const Locale('fa'),
    );
    expect(AppStrings.resolve(null, supported), const Locale('en'));
  });

  test(
    'loads every catalog and keeps user input literal in formatted messages',
    () async {
      for (final locale in AppStrings.supportedLocales) {
        final text = await AppStrings.load(locale);
        expect(text.locale, locale);
        expect(
          GlobalMaterialLocalizations.delegate.isSupported(locale),
          isTrue,
          reason: locale.toString(),
        );
        expect(text.library, isNotEmpty);
        expect(text.languageName(locale.toLanguageTag()), isNotEmpty);
        expect(text.bookAdded(r'One {0} $1'), contains(r'One {0} $1'));
        expect(text.ruleCount(2), contains(text.formatNumber(2)));
      }
      final english = await AppStrings.load(const Locale('en'));
      expect(english.ruleCount(1), '1 rule');
      expect(english.ruleCount(9), '9 rules');
      expect(english.ruleCount(1200), '1,200 rules');
      final persian = await AppStrings.load(const Locale('fa'));
      expect(persian.ruleCount(1200), contains(persian.formatNumber(1200)));
      expect(english.importingCategories(3, 9), 'Importing categories: 3/9');
      expect((await AppStrings.load(const Locale('es'))).library, 'Biblioteca');
      expect((await AppStrings.load(const Locale('fa'))).library, 'کتابخانه');
    },
  );
  test('uses English for missing keys in a partial catalog', () async {
    final previous = AppStrings.testCatalogLoader;
    addTearDown(() => AppStrings.testCatalogLoader = previous);
    AppStrings.testCatalogLoader = (_) async => '{"library":"Biblioteca"}';
    final partial = await AppStrings.load(const Locale('es'));
    expect(partial.library, 'Biblioteca');
    expect(partial.readingGoals, 'Reading goals');
  });

  test('uses translated workflow labels and localized speed units', () async {
    final english = await AppStrings.load(const Locale('en'));
    final spanish = await AppStrings.load(const Locale('es'));
    expect(english.selectMigrationSource, 'Select a source to migrate to');
    expect(english.readingRate(120), '120 WPM');
    expect(english.bookTitle, 'Book title');
    expect(english.resetStatistics, 'Reset statistics');
    expect(spanish.readingHub, 'Centro de lectura');
    expect(spanish.migrate, 'Migrar');
    expect(spanish.tracking, 'Seguimiento');
    expect(spanish.noMatchesFound, 'No se encontraron coincidencias');
    expect(spanish.readingRate(120), '120 PPM');
    expect(spanish.readingGoals, 'Objetivos de lectura');
    for (final locale in AppStrings.supportedLocales) {
      final text = await AppStrings.load(locale);
      expect(text.readingRate(120), isNotEmpty);
      expect(text.formatNumber(120), isNotEmpty);
    }
  });
}
