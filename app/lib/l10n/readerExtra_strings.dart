part of 'app_strings.dart';

extension ReaderExtraStrings on AppStrings {
  String get readerFindCleaned =>
      _text('readerExtra.findCleaned', 'Find in cleaned text');
  String get readerFindCleanedUnavailable => _text(
    'readerExtra.findCleanedUnavailable',
    'Can’t search this cleaned chapter. Choose Show original to search the original text.',
  );
  String get readerDecreaseSize =>
      _text('readerExtra.decreaseSize', 'Decrease font size');
  String get readerIncreaseSize =>
      _text('readerExtra.increaseSize', 'Increase font size');
  String get readerSeekText =>
      _text('readerExtra.seekText', 'Switch slider to reading progress');
  String get readerSeekChapter =>
      _text('readerExtra.seekChapter', 'Switch slider to chapters');
  String get readerWifiPreload =>
      _text('readerExtra.wifiPreload', 'Download the next chapter on Wi-Fi');
  String get readerWifiPreloadHint => _text(
    'readerExtra.wifiPreloadHint',
    'While reading, ask the enabled source for one missing chapter and save it offline. Starts on verified Wi-Fi only. A transfer may continue if the network changes. Skips private reading, mature sources and infinite scroll.',
  );
  String get readerShowCharacterArt =>
      _text('readerExtra.showCharacterArt', 'Show character art');
  String get readerShowCharacterArtHint => _text(
    'readerExtra.showCharacterArtHint',
    'Show a gallery shortcut in book details.',
  );
  String get readerOnlyUpdateOnFinding => _text(
    'readerExtra.onlyUpdateOnFinding',
    'Only update on finding a novel',
  );
  String get readerOnlyUpdateHint => _text(
    'readerExtra.onlyUpdateHint',
    'Add new source books to your library only from search results. You can still preview chapters.',
  );
  String get readerSearchToAdd =>
      _text('readerExtra.searchToAdd', 'Search to add');
  String get readerAllSources => _text('readerExtra.allSources', 'All sources');
  String get readerLoadMoreSources =>
      _text('readerExtra.loadMoreSources', 'Load more across all sources');
  String readerSourceCount(String name, int count) =>
      _text('readerExtra.sourceCount', '{0} ({1})', [name, count]);
  String readerSpacingPixels(String amount) =>
      _text('readerExtra.spacingPixels', '{0} px', [amount]);
  String get readerScrollbarDrag =>
      _text('readerExtra.scrollbarDrag', 'Scrollbar dragging');
  String get readerContentPadding =>
      _text('readerExtra.contentPadding', 'Content padding');
  String get readerContentTop =>
      _text('readerExtra.contentTop', 'Space above the text');
  String get readerContentBottom =>
      _text('readerExtra.contentBottom', 'Space below the text');
  String get readerOffsetHint => _text(
    'readerExtra.offsetHint',
    'Speed sets the distance in physical pixels per interval.',
  );
  String get readerChapterComplete =>
      _text('readerExtra.chapterComplete', 'Chapter complete');
  String get readerComments => _text('readerExtra.comments', 'View comments');
  String get readerPullNext =>
      _text('readerExtra.pullNext', 'Pull up to continue reading');
  String get readerLoadComments =>
      _text('readerExtra.loadComments', 'Load community reviews');
  String get readerFetchConsent => _text(
    'readerExtra.fetchConsent',
    'Send the book title to the community service to find reviews? Your local notes stay private.',
  );
  String get readerPublishConsent => _text(
    'readerExtra.publishConsent',
    'The community will see your account, book and chapter titles, rating and review. Check for spoilers before publishing.',
  );
  String get readerArtPrompt =>
      _text('readerExtra.artPrompt', 'Create chapter art prompt');
  String get readerScene => _text('readerExtra.scene', 'Scene');
  String get readerPromptPrivacy => _text(
    'readerExtra.promptPrivacy',
    'Use the chapter title and opening excerpt to draft an image prompt on this device. Nothing is sent. Review the text before copying.',
  );
  String get readerPromptLabel =>
      _text('readerExtra.promptLabel', 'Editable image prompt');
  String readerPromptAuto(String title, String excerpt) => _text(
    'readerExtra.promptAuto',
    'Illustrate the most striking moment in {0}. Choose a focal subject and lighting that reflect this passage. No lettering.\n\n{1}',
    [title, excerpt],
  );
  String readerPromptCharacter(String title, String excerpt) => _text(
    'readerExtra.promptCharacter',
    'Paint a character portrait for {0}. Use the expressions, clothing and gestures described in this passage. No lettering.\n\n{1}',
    [title, excerpt],
  );
  String readerPromptScene(String title, String excerpt) => _text(
    'readerExtra.promptScene',
    'Create a wide scene for {0}. Show the setting, spatial relationships, light and mood from this passage. No lettering.\n\n{1}',
    [title, excerpt],
  );
  String get readerParagraphHint => _text(
    'readerExtra.paragraphHint',
    'Long-press text to translate a paragraph. This also enables text selection.',
  );
  String get readerTranslatePassage =>
      _text('readerExtra.translatePassage', 'Translate passage');
  String get readerTranslateNext =>
      _text('readerExtra.translateNext', 'Translate next chapter');
  String get readerAlreadyTranslated => _text(
    'readerExtra.alreadyTranslated',
    'The next chapter already has a saved translation.',
  );
  String get readerWindowUnavailable => _text(
    'readerExtra.windowUnavailable',
    'Could not access window preferences.',
  );
  String get readerWindowHint => _text(
    'readerExtra.windowHint',
    'Open books from the library in a separate window or browser tab. If blocked, open here.',
  );
  String get stepFilters =>
      _text('readerExtra.stepFilters', 'Chapter navigation filters');
  String get stepUnread =>
      _text('readerExtra.stepUnread', 'Skip read chapters');
  String get stepOffline =>
      _text('readerExtra.stepOffline', 'Offline chapters only');
  String get stepDifferent =>
      _text('readerExtra.stepDifferent', 'Skip repeats of the current title');
  String get stepHint => _text(
    'readerExtra.stepHint',
    'Applies to Previous and Next. The drawer, slider and infinite scroll keep all chapters. Wi-Fi preloading pauses while filters are active.',
  );
  String get stepNoMatch => _text(
    'readerExtra.stepNoMatch',
    'No matching chapter in this direction. You can still choose one from the chapter list.',
  );
  String get stepUpgrade => _text(
    'readerExtra.stepUpgrade',
    'The current host cannot filter chapter changes. Update it or choose a chapter from the list.',
  );
  String get stepFailed => _text(
    'readerExtra.stepFailed',
    'Couldn’t find the next matching chapter. Try again or choose from the list.',
  );
}
