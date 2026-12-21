part of 'app_strings.dart';

extension SuiteStrings on AppStrings {
  String get suiteTitle =>
      _text('suite.title', 'Translation & Text Suite');
  String get suiteModels =>
      _text('suite.models', 'AI Models');
  String get suiteModel =>
      _text('suite.model', 'AI Model');
  String get suiteStyle =>
      _text('suite.style', 'Context & Style');
  String get suiteCleanup =>
      _text('suite.cleanup', 'Text Cleanup');
  String get suiteSaved =>
      _text('suite.saved', 'Translation settings saved.');
  String get suiteDictionary =>
      _text('suite.dictionary', 'Glossary Dictionary');
  String get suiteReplacements =>
      _text('suite.replacements', 'Custom replacement rules');
  String get suiteNavigation =>
      _text('suite.navigation', 'Hide chapter links and navigation hints.');
  String get suitePromotion =>
      _text('suite.promotion', 'Hide lines that promote sites or groups.');
  String get suiteWatermark =>
      _text('suite.watermark', 'Hide source links and translator credits.');
  String get suiteBrackets =>
      _text('suite.brackets', 'Hide lines enclosed in square brackets.');
  String suiteTokens(String v0) =>
      _text('suite.tokens', '{0}K', [v0]);
}
