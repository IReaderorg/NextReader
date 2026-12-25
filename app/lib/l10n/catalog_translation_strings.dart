part of 'app_strings.dart';

extension CatalogTextStrings on AppStrings {
  String get catalogTextTitle =>
      _text('catalogText.title', 'Translate while browsing');
  String get catalogTextHint => _text(
    'catalogText.hint',
    'Choose which public source details to translate.',
  );
  String get catalogTextPrivacy => _text(
    'catalogText.privacy',
    'Unavailable while locked or in incognito mode.',
  );
  String catalogTextConsent(String v0, String v1) => _text(
    'catalogText.consent',
    'For 30 minutes, send the selected public catalog fields to {0} for translation into {1}. This may use paid credits. Mature sources are excluded. Locking the app or using incognito ends access.',
    [v0, v1],
  );
  String get catalogTextNames =>
      _text('catalogText.names', 'Auto-translate book titles');
  String get catalogTextDescriptions =>
      _text('catalogText.descriptions', 'Auto-translate descriptions');
  String get catalogTextEnable =>
      _text('catalogText.enable', 'Allow for 30 minutes');
  String catalogTextActive(String v0) =>
      _text('catalogText.active', 'Translating with {0}', [v0]);
  String get catalogTextStop => _text('catalogText.stop', 'Stop');
  String get catalogTextFailed => _text(
    'catalogText.failed',
    'Catalog translation stopped. Original text is available. Review your translation settings before retrying.',
  );
}
