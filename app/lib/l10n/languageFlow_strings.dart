part of 'app_strings.dart';

extension LanguageFlowStrings on AppStrings {
  String get languageFlowFilterNotes => _text(
    'languageFlow.filterNotes',
    'Filter notes on this page',
  );
  String get languageFlowShowPassage => _text(
    'languageFlow.showPassage',
    'Show full passage',
  );
  String get languageFlowHidePassage => _text(
    'languageFlow.hidePassage',
    'Collapse passage',
  );
  String get languageFlowSwapLanguages => _text(
    'languageFlow.swapLanguages',
    'Swap languages',
  );
  String languageFlowFirstChapters(int count) => _text(
    'languageFlow.firstChapters',
    'First {0} selected chapters',
    [formatNumber(count)],
  );
  String get languageFlowAlreadyQueued => _text(
    'languageFlow.alreadyQueued',
    'These chapters are already in the translation queue.',
  );
}
