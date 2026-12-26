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
  String get readingFlowGoToMatch =>
      _text('readingFlow.goToMatch', 'Go to match');
  String get readingFlowMatchNumber =>
      _text('readingFlow.matchNumber', 'Match number');
  String readingFlowMatchRange(int total) => _text(
    'readingFlow.matchRange',
    'Enter a match number from 1 to {0}.',
    [formatNumber(total)],
  );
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
  String get readingFlowPageTaps =>
      _text('readingFlow.pageTaps', 'Page tap zones');
  String get readingFlowStripTaps =>
      _text('readingFlow.stripTaps', 'Strip tap zones');
  String get readingFlowTapDefault =>
      _text('readingFlow.tapDefault', 'Default');
  String get readingFlowTapText =>
      _text('readingFlow.tapText', 'Follow text settings');
  String get readingFlowTapHorizontal =>
      _text('readingFlow.tapHorizontal', 'Left and right');
  String get readingFlowTapVertical =>
      _text('readingFlow.tapVertical', 'Top and bottom');
  String get readingFlowTapControlsOnly => _text(
    'readingFlow.tapControlsOnly',
    'Tap anywhere to show or hide controls.',
  );
  String get readingFlowTapSidesRtl => _text(
    'readingFlow.tapSidesRtl',
    'Left and right swap in right-to-left reading.',
  );
  String readingFlowVerticalTapGuide(String top, String bottom) => _text(
    'readingFlow.verticalTapGuide',
    'Top · {0}\nCenter · Show or hide controls\nBottom · {1}',
    [top, bottom],
  );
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
  String get readingFlowExportNotebook => _text(
    'readingFlow.exportNotebook',
    'Export notebook',
  );
  String get readingFlowExportNotesHint => _text(
    'readingFlow.exportNotesHint',
    'Includes all notes and highlights that match your filters across all pages. Keep the file private. It contains your quotes and notes.',
  );
  String get readingFlowExportBookmarksHint => _text(
    'readingFlow.exportBookmarksHint',
    'Includes all bookmarked chapters in this book that match your filters across all pages. Chapter titles may reveal what you read. Keep the file private.',
  );
  String get readingFlowExportPlain => _text(
    'readingFlow.exportPlain',
    'Plain text',
  );
  String get readingFlowExportMarkdown => _text(
    'readingFlow.exportMarkdown',
    'Markdown',
  );
  String get readingFlowExportSave => _text(
    'readingFlow.exportSave',
    'Save locally…',
  );
  String get readingFlowExportLimit => _text(
    'readingFlow.exportLimit',
    'Exports are limited to 2 MiB and 10,000 entries. Narrow your filters and try again.',
  );
  String get readingFlowExportChanged => _text(
    'readingFlow.exportChanged',
    'The notebook changed. Review the results and try again.',
  );
  String get readingFlowExportUnsupported => _text(
    'readingFlow.exportUnsupported',
    'Notebook export is unavailable in this version.',
  );
  String get readingFlowExportFailed => _text(
    'readingFlow.exportFailed',
    'Could not save the file. Try again.',
  );
  String get readingFlowExportSaved => _text(
    'readingFlow.exportSaved',
    'File saved locally.',
  );
  String get readingFlowFontPrivacy => _text(
    'readingFlow.fontPrivacy',
    'Browse the catalog offline. Only preview or download contacts Google. Your book text stays on this device.',
  );
  String get readingFlowFontSpecimen => _text(
    'readingFlow.fontSpecimen',
    'Fixed sample from Google',
  );
  String get readingFlowFontPreviewRequest => _text(
    'readingFlow.fontPreviewRequest',
    'Load sample from Google',
  );
  String get readingFlowFontCompare => _text(
    'readingFlow.fontCompare',
    'Compare on this device',
  );
  String get readingFlowFontLocal => _text(
    'readingFlow.fontLocal',
    'Saved on this device',
  );
  String get readingFlowFontCompareHint => _text(
    'readingFlow.fontCompareHint',
    'Save this style to compare it with your current font using the same sample.',
  );
  String get readingFlowFontLocalError => _text(
    'readingFlow.fontLocalError',
    'Could not preview this saved font. Your current font hasn’t changed.',
  );
  String readingFlowRetryImage(int number) => _text(
    'readingFlow.retryImage',
    'Retry image {0}',
    [formatNumber(number)],
  );
  String readingFlowChapterRetry(int number) => _text(
    'readingFlow.chapterRetry',
    'Could not open chapter {0} on this device.',
    [formatNumber(number)],
  );
  String readingFlowChapterMissing(int number) => _text(
    'readingFlow.chapterMissing',
    'Chapter {0} isn’t saved on this device. Opening it may contact the book’s source.',
    [formatNumber(number)],
  );
  String get readingFlowBookmarksRefreshed => _text(
    'readingFlow.bookmarksRefreshed',
    'Bookmarks changed. Review the updated bookmark and tap again to change it.',
  );
  String get readingFlowBookmarkCatalogChanged => _text(
    'readingFlow.bookmarkCatalogChanged',
    'The chapter list changed. Reopen this book before changing bookmarks.',
  );
  String get readingFlowWidePages => _text(
    'readingFlow.widePages',
    'Show wide pages on their own',
  );
  String get readingFlowWideUnavailable => _text(
    'readingFlow.wideUnavailable',
    'Automatic pairing needs known page sizes.',
  );
  String readingFlowFocusPage(int page) => _text(
    'readingFlow.focusPage',
    'Focus page {0}',
    [formatNumber(page)],
  );
  String readingFlowPassageStart(int position) => _text(
    'readingFlow.passageStart',
    'Character {0}',
    [formatNumber(position)],
  );
  String readingFlowResultRange(int first, int last) => _text(
    'readingFlow.resultRange',
    'Results {0}–{1}',
    [formatNumber(first), formatNumber(last)],
  );
  String get readingFlowContinueSearch =>
      _text('readingFlow.continueSearch', 'Continue search');
  String readingFlowScanFrom(int chapter) => _text(
    'readingFlow.scanFrom',
    'More text to search from chapter {0}.',
    [formatNumber(chapter)],
  );
  String get readingFlowMoreResults =>
      _text('readingFlow.moreResults', 'More results available');
  String get readingFlowShowNote =>
      _text('readingFlow.showNote', 'Show full note');
  String get readingFlowHideNote =>
      _text('readingFlow.hideNote', 'Collapse note');
  String get readingFlowNoMoreHits => _text(
    'readingFlow.noMoreHits',
    'No more matches. Use Previous to return to earlier results.',
  );
  String get readingFlowPageText =>
      _text('readingFlow.pageText', 'Read or translate page text');
  String get readingFlowFindSaved =>
      _text('readingFlow.findSaved', 'Find in saved translation');
  String get readingFlowFilterChapters =>
      _text('readingFlow.filterChapters', 'Filter chapters');
  String get readingFlowAvailableOffline =>
      _text('readingFlow.availableOffline', 'Available offline');
  String get readingFlowImageDisplay =>
      _text('readingFlow.imageDisplay', 'Image display');
  String get readingFlowGrayscale =>
      _text('readingFlow.grayscale', 'Grayscale');
  String get readingFlowInvertImages =>
      _text('readingFlow.invertImages', 'Invert colors');
  String get readingFlowTrimPages =>
      _text('readingFlow.trimPages', 'Crop borders in paged mode');
  String get readingFlowTrimStrip =>
      _text('readingFlow.trimStrip', 'Crop borders in strip mode');
  String get readingFlowRotateWide =>
      _text('readingFlow.rotateWide', 'Rotate wide pages to fit');
  String get readingFlowWideDisplay =>
      _text('readingFlow.wideDisplay', 'Wide pages');
  String get readingFlowWideHint => _text(
    'readingFlow.wideHint',
    'Choose how single landscape pages appear on a portrait screen.',
  );
  String get readingFlowWideFit =>
      _text('readingFlow.wideFit', 'Use page fit');
  String get readingFlowSplitOrder =>
      _text('readingFlow.splitOrder', 'Split in reading order');
  String get readingFlowSplitReverse =>
      _text('readingFlow.splitReverse', 'Split in reverse order');
  String get readingFlowSplitStrip =>
      _text('readingFlow.splitStrip', 'Split wide images in strip mode');
  String get readingFlowStripWideDisplay =>
      _text('readingFlow.stripWideDisplay', 'Wide images in strip mode');
  String get readingFlowStripWideHint => _text(
    'readingFlow.stripWideHint',
    'Rotation applies only on a portrait screen. Splitting stacks the halves vertically.',
  );
  String get readingFlowStripWhole =>
      _text('readingFlow.stripWhole', 'Show whole image');
  String get readingFlowReverseStrip =>
      _text('readingFlow.reverseStrip', 'Reverse the order of the two halves');
  String get readingFlowFirstHalf =>
      _text('readingFlow.firstHalf', 'First half');
  String get readingFlowSecondHalf =>
      _text('readingFlow.secondHalf', 'Second half');
  String get readingFlowScrollbarSide =>
      _text('readingFlow.scrollbarSide', 'Scrollbar side');
  String get readingFlowScrollbarAuto =>
      _text('readingFlow.scrollbarAuto', 'Automatic');
  String get readingFlowScrollbarLeft =>
      _text('readingFlow.scrollbarLeft', 'Left');
  String get readingFlowScrollbarRight =>
      _text('readingFlow.scrollbarRight', 'Right');
  String get readingFlowRotateNormal =>
      _text('readingFlow.rotateNormal', 'Normal');
  String get readingFlowRotateClockwise =>
      _text('readingFlow.rotateClockwise', 'Clockwise');
  String get readingFlowRotateCounterclockwise =>
      _text('readingFlow.rotateCounterclockwise', 'Counterclockwise');
  String get readingFlowRotateHint => _text(
    'readingFlow.rotateHint',
    'Only single landscape pages on a portrait screen can rotate.',
  );
  String get readingFlowTrimUnavailable => _text(
    'readingFlow.trimUnavailable',
    'This version cannot crop borders. Showing original images.',
  );
  String get readingFlowStripDoubleTap => _text(
    'readingFlow.stripDoubleTap',
    'Double-tap to zoom in strip mode',
  );
  String get readingFlowDoubleTapDuration =>
      _text('readingFlow.doubleTapDuration', 'Double-tap zoom duration');
  String get readingFlowInstantZoom =>
      _text('readingFlow.instantZoom', 'Instant');
  String get readingFlowZoomNoMotion =>
      _text('readingFlow.zoomNoMotion', 'Zoom is instant while animations are off.');
  String readingFlowRestoreZoomDuration(String duration) => _text(
    'readingFlow.restoreZoomDuration',
    'Restore default ({0})',
    [duration],
  );
  String readingFlowStripPadding(int percent) => _text(
    'readingFlow.stripPadding',
    'Strip margin on each side · {0}%',
    [formatNumber(percent)],
  );
  String get readingFlowImageSession => _text(
    'readingFlow.imageSession',
    'Changes apply only to this private reading session.',
  );
  String get readingFlowImageDefaults => _text(
    'readingFlow.imageDefaults',
    'These settings apply to all books and online chapters.',
  );
  String get readingFlowPagedBilingualNarrow => _text(
    'readingFlow.pagedBilingualNarrow',
    'Showing both languages in sequence until there is room for two columns.',
  );
  String get readingFlowSaveLayout =>
      _text('readingFlow.saveLayout', 'Save layout for this book');
  String get readingFlowImageTint => _text('readingFlow.imageTint', 'Image tint');
  String get readingFlowTintStrength =>
      _text('readingFlow.tintStrength', 'Tint strength');
  String get readingFlowWarmTint => _text('readingFlow.warmTint', 'Warm paper');
  String get readingFlowTintBlend => _text('readingFlow.tintBlend', 'Blend mode');
  String get readingFlowTintMultiply =>
      _text('readingFlow.tintMultiply', 'Multiply');
  String get readingFlowTintScreen => _text('readingFlow.tintScreen', 'Screen');
  String get readingFlowAddToGlossary =>
      _text('readingFlow.addToGlossary', 'Add to book glossary');
  String get readingFlowUseTextTool =>
      _text('readingFlow.useTextTool', 'Use text tool');
  String get readingFlowSelectionActions =>
      _text('readingFlow.selectionActions', 'Selection actions');
  String get readingFlowRetryFontPreview =>
      _text('readingFlow.retryFontPreview', 'Retry preview');
  String readingFlowShowSavedFontStyle(String style) =>
      _text('readingFlow.showSavedFontStyle', 'Show saved style {0}', [style]);
  String get readingFlowCustomizeFontSample =>
      _text('readingFlow.customizeFontSample', 'Customize preview');
  String get readingFlowFontSampleSize =>
      _text('readingFlow.fontSampleSize', 'Preview size');
  String get readingFlowFontSampleHint => _text(
    'readingFlow.fontSampleHint',
    'This text stays on this device and is cleared when you close the preview.',
  );
  String get readingFlowCopyDraft =>
      _text('readingFlow.copyDraft', 'Copy draft');
  String get readingFlowDraftDetached => _text(
    'readingFlow.draftDetached',
    'The passage or note changed. You can still copy your draft before closing.',
  );
  String get readingFlowChapterFiltersCleared => _text(
    'readingFlow.chapterFiltersCleared',
    'Cleared the filters hiding this chapter.',
  );
  String get readingFlowUnreadOffline =>
      _text('readingFlow.unreadOffline', 'Unread offline');
  String get readingFlowBookmarkedOffline =>
      _text('readingFlow.bookmarkedOffline', 'Bookmarked offline');
  String get readingFlowDefaultLayout =>
      _text('readingFlow.defaultLayout', 'Use default layout');
  String get readingFlowLayoutSaved =>
      _text('readingFlow.layoutSaved', 'Layout saved for this book.');
  String get readingFlowLayoutReset => _text(
    'readingFlow.layoutReset',
    'This book now uses the default layout.',
  );
  String get readingFlowLayoutChanged => _text(
    'readingFlow.layoutChanged',
    'The saved layout changed. Reopen this book before saving again.',
  );
  String get readingFlowLayoutFailed => _text(
    'readingFlow.layoutFailed',
    'Could not save this book’s layout. Try again.',
  );
}
