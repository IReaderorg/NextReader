part of 'app_strings.dart';

extension ReadingFlowStrings on AppStrings {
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
