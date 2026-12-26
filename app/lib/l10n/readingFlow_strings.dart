part of 'app_strings.dart';

extension ReadingFlowStrings on AppStrings {
  String get readingFlowChooseEdition =>
      _text('readingFlow.chooseEdition', 'Choose text for this chapter');
  String get readingFlowShareTranslation =>
      _text('readingFlow.shareTranslation', 'Share translated text');
  String get readingFlowLoadTranslation =>
      _text('readingFlow.loadTranslation', 'Load saved translation');
  String get readingFlowNoMatchingTranslation => _text(
    'readingFlow.noMatchingTranslation',
    'No saved translation matches this chapter. Showing the original.',
  );
  String get readingFlowOldTranslation => _text(
    'readingFlow.oldTranslation',
    'The saved translation no longer matches the next chapter. Review it in Saved translations.',
  );
  String get readingFlowFitPage =>
      _text('readingFlow.fitPage', 'Fit whole page');
  String get readingFlowFitHeight =>
      _text('readingFlow.fitHeight', 'Fit to height');
  String get readingFlowCoverFirst =>
      _text('readingFlow.coverFirst', 'Two pages · cover first');
  String get readingFlowPairFirst =>
      _text('readingFlow.pairFirst', 'Two pages · pair from page one');
  String get readingFlowPanLeft =>
      _text('readingFlow.panLeft', 'Pan left');
  String get readingFlowPanRight =>
      _text('readingFlow.panRight', 'Pan right');
  String get readingFlowListenFromHere =>
      _text('readingFlow.listenFromHere', 'Listen from here');
  String get readingFlowContinueFind =>
      _text('readingFlow.continueFind', 'Select Next to keep searching');
  String get readingFlowFindOriginal => _text(
    'readingFlow.findOriginal',
    'Search uses the original chapter text. Show the original for this chapter? Your reading preferences will stay the same.',
  );
  String get readingFlowPreviousMatch =>
      _text('readingFlow.previousMatch', 'Previous match');
  String get readingFlowNextMatch =>
      _text('readingFlow.nextMatch', 'Next match');
  String readingFlowMatch(int current, int total) => _text(
    'readingFlow.match',
    'Match {0} of {1}',
    [formatNumber(current), formatNumber(total)],
  );
  String readingFlowMoreMatches(int current, int total) => _text(
    'readingFlow.moreMatches',
    'Match {0} of at least {1}',
    [formatNumber(current), formatNumber(total)],
  );
  String get readingFlowSearchResults =>
      _text('readingFlow.searchResults', 'Search in notebook');
  String get readingFlowHighlight =>
      _text('readingFlow.highlight', 'Highlight');
  String get readingFlowNote => _text('readingFlow.note', 'Note');
  String get readingFlowFirstPage =>
      _text('readingFlow.firstPage', 'First page');
  String get readingFlowBookmarkChanged => _text(
    'readingFlow.bookmarkChanged',
    'This chapter bookmark has changed. Reopen the notebook to see the latest bookmarks.',
  );
  String get readingFlowPassageUnavailable => _text(
    'readingFlow.passageUnavailable',
    'Could not match this passage to a chapter on this device. Your reading position has not changed.',
  );
  String readingFlowDecrease(String setting) =>
      _text('readingFlow.decrease', 'Decrease {0}', [setting]);
  String readingFlowIncrease(String setting) =>
      _text('readingFlow.increase', 'Increase {0}', [setting]);
  String get readingFlowOriginal =>
      _text('readingFlow.original', 'Original');
  String get readingFlowTranslateParagraph =>
      _text('readingFlow.translateParagraph', 'Translate paragraph');
  String readingFlowTapGuide(String left, String right) => _text(
    'readingFlow.tapGuide',
    'Left edge · {0}\nCenter · Show or hide controls\nRight edge · {1}',
    [left, right],
  );
  String readingFlowVolumeGuide(String up, String down) => _text(
    'readingFlow.volumeGuide',
    'Volume up · {0}\nVolume down · {1}',
    [up, down],
  );
  String get readingFlowFitWidth =>
      _text('readingFlow.fitWidth', 'Fit to width');
  String get readingFlowSinglePage =>
      _text('readingFlow.singlePage', 'Single page');
  String get readingFlowCancelPreview =>
      _text('readingFlow.cancelPreview', 'Stop preview');
  String get readingFlowActiveFont =>
      _text('readingFlow.activeFont', 'Current font');
  String readingFlowOfflineStyles(int saved, int total) => _text(
    'readingFlow.offlineStyles',
    'Downloaded styles · {0}/{1}',
    [formatNumber(saved), formatNumber(total)],
  );
}
