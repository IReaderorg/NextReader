part of 'app_strings.dart';

extension ProviderOnlineStrings on AppStrings {
  String get providerOnlineBefore => _text(
    'providerOnline.before',
    'Load the chapter list from the websites below to compare it with your missing chapters. You choose which chapters to download.',
  );
  String get providerOnlineLoad =>
      _text('providerOnline.load', 'Compare chapters');
  String get providerOnlineGuidance => _text(
    'providerOnline.guidance',
    'Select up to 8 matching chapters. To change a match, enter its chapter number on the other website.',
  );
  String providerOnlineTarget(String v0) => _text(
    'providerOnline.target',
    'Chapter number in the other list (1–{0})',
    [v0],
  );
  String get providerOnlineAdjust =>
      _text('providerOnline.adjust', 'Change match');
  String providerOnlineDownload(String v0) =>
      _text('providerOnline.download', 'Download selected ({0})', [v0]);
  String get providerOnlineApprove => _text(
    'providerOnline.approve',
    'Download the selected chapters from this edition? The reader will compare the list again before saving anything.',
  );
  String get providerOnlineNext =>
      _text('providerOnline.next', 'Compare the next page');
  String get providerOnlineNextHint => _text(
    'providerOnline.nextHint',
    'Clear your selection or download these chapters before continuing.',
  );
  String get providerOnlineTitle =>
      _text('providerOnline.title', 'Recover from website');
  String providerOnlineInvalidTarget(String v0) => _text(
    'providerOnline.invalidTarget',
    'Enter a chapter number from 1 to {0}.',
    [v0],
  );
  String get providerOnlineAdjustHint => _text(
    'providerOnline.adjustHint',
    'Enter the chapter number as it appears in the other list. Leave this blank to return to automatic matching. The reader will reload the list.',
  );
}
