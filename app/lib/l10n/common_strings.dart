part of 'app_strings.dart';

extension CommonStrings on AppStrings {
  String get searchSettings =>
      _text('common.searchSettings', 'Search settings');
  String get searchSettingsHint =>
      _text('common.searchSettingsHint', 'Search settings...');
  String get closeSearch => _text('common.closeSearch', 'Close search');
  String get noMatchingSettings =>
      _text('common.noMatchingSettings', 'No matching settings');
  String get settingsNoMatchHint => _text(
    'common.settingsNoMatchHint',
    'Try a different keyword such as theme, TTS, sync, or backup.',
  );
  String get clearSearch => _text('common.clearSearch', 'Clear search');
  String get copied => _text('common.copied', 'Copied');
  String get copyFailed =>
      _text('common.copyFailed', 'Could not copy this text.');
}
