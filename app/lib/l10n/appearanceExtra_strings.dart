part of 'app_strings.dart';

extension AppearanceExtraStrings on AppStrings {
  String get generalSummary =>
      _text('appearanceExtra.generalSummary', 'Language, updates and display');
  String get generalLanguages =>
      _text('appearanceExtra.generalLanguages', 'Language & translation');
  String get generalAutoDownload =>
      _text('appearanceExtra.generalAutoDownload', 'Auto download');
  String get generalTranslationHint => _text(
    'appearanceExtra.generalTranslationHint',
    'Providers, batch translation and catalog translation',
  );
  String get generalUpdates =>
      _text('appearanceExtra.generalUpdates', 'App updates & display');
  String get generalHistoryTab =>
      _text('appearanceExtra.generalHistoryTab', 'Show History in navigation');
  String get generalHistoryHint => _text(
    'appearanceExtra.generalHistoryHint',
    'Hiding this tab keeps your history. Use incognito mode to stop recording visits.',
  );
  String get generalInterface =>
      _text('appearanceExtra.generalInterface', 'User interface');
  String get generalPerformanceOverride => _text(
    'appearanceExtra.generalPerformanceOverride',
    'Limits thumbnails to 128 px, reduces motion and turns off haptics and loading animations. Turn off to restore your choices.',
  );
  String get appearanceFontCustomization => _text(
    'appearanceExtra.appearanceFontCustomization',
    'Font customization',
  );
  String get appearanceFontHint =>
      _text('appearanceExtra.appearanceFontHint', 'Font for the app interface');
  String get appearanceCustomize =>
      _text('appearanceExtra.appearanceCustomize', 'Color customization');
  String get appearanceDarkThemes =>
      _text('appearanceExtra.appearanceDarkThemes', 'Dark themes');
  String get appearanceLightThemes =>
      _text('appearanceExtra.appearanceLightThemes', 'Light themes');
  String appearanceThemeCount(int count) => _text(
    'appearanceExtra.appearanceThemeCount',
    'Available themes: {0}',
    [formatNumber(count)],
  );
  String get appearanceAppFont =>
      _text('appearanceExtra.appFont', 'App UI font');
  String get appearanceFollowReader =>
      _text('appearanceExtra.followReader', 'Follow reader font');
  String get appearanceToolbar =>
      _text('appearanceExtra.toolbar', 'Toolbar color');
  String get appearanceMaterialYou =>
      _text('appearanceExtra.materialYou', 'Material You');
  String get appearanceMaterialHint => _text(
    'appearanceExtra.materialHint',
    'Use Android system colors instead of custom accents.',
  );
  String get appearanceCoverTheme =>
      _text('appearanceExtra.coverTheme', 'Use cover colors');
  String get appearanceCoverHint => _text(
    'appearanceExtra.coverHint',
    'Use the saved cover to color book details.',
  );
  String get appearanceSaveFailed => _text(
    'appearanceExtra.appearanceSaveFailed',
    'Could not save this theme. Try a shorter name or remove a saved theme.',
  );
  String get appearanceImportFailed => _text(
    'appearanceExtra.appearanceImportFailed',
    'Could not finish importing this theme. Check your saved themes and try again.',
  );
}
