part of 'app_strings.dart';

extension ImageReaderStrings on AppStrings {
  String get imageReaderOpen =>
      _text('imageReader.open', 'View illustrated pages');
  String get imageReaderText => _text('imageReader.text', 'Return to text');
  String get imageReaderWithText =>
      _text('imageReader.withText', 'Read with text and images');
  String get imageReaderImagesOnly =>
      _text('imageReader.imagesOnly', 'Show images only');
  String get imageReaderTextOmitted => _text(
    'imageReader.textOmitted',
    'Some text is missing from this chapter.',
  );
  String get imageReaderRequestPages =>
      _text('imageReader.requestPages', 'Load this chapter’s page list?');
  String get imageReaderRequestHint => _text(
    'imageReader.requestHint',
    'The source can contact these sites for the selected chapter. Images require separate approval.',
  );
  String get imageReaderLoadOnline =>
      _text('imageReader.loadOnline', 'Load missing pages online');
  String get imageReaderOfflineGap =>
      _text('imageReader.offlineGap', 'This page isn’t available offline.');
  String get imageReaderCacheHint => _text(
    'imageReader.cacheHint',
    'Cacheable pages stay available for up to 7 days. Low storage or site rules '
        'can shorten this. Downloads are kept until removed.',
  );
  String get imageReaderCachedPages =>
      _text('imageReader.cachedPages', 'Cached pages');
  String get imageReaderCachePartial => _text(
    'imageReader.cachePartial',
    'Only some pages may be available offline. Go online to load missing pages.',
  );
  String get imageReaderChapterDownload =>
      _text('imageReader.chapterDownload', 'Download chapter');
  String get imageReaderChapterSaved =>
      _text('imageReader.chapterSaved', 'Chapter downloaded');
  String get imageReaderMode => _text('imageReader.mode', 'Page layout');
  String get imageReaderLtr => _text('imageReader.ltr', 'Left to right');
  String get imageReaderRtl => _text('imageReader.rtl', 'Right to left');
  String get imageReaderWebtoon =>
      _text('imageReader.webtoon', 'Vertical strip');
  String get imageReaderDefaultFit =>
      _text('imageReader.defaultFit', 'Default page fit');
  String get imageReaderDefaultMode =>
      _text('imageReader.defaultMode', 'Default page layout');
  String get imageReaderLayoutHint => _text(
    'imageReader.layoutHint',
    'Saved book layouts take priority. Online chapters can specify their own reading direction.',
  );
  String get imageReaderStripGap =>
      _text('imageReader.stripGap', 'Space between strip pages');
  String get imageReaderSeamless => _text('imageReader.seamless', 'No gap');
  String get imageReaderPrevious =>
      _text('imageReader.previous', 'Previous page');
  String imageReaderPage(int current, int total) => _text(
    'imageReader.page',
    'Page {0} of {1}',
    [formatNumber(current), formatNumber(total)],
  );
  String get imageReaderOnline =>
      _text('imageReader.online', 'Read illustrated chapters online');
  String get imageReaderOrigins =>
      _text('imageReader.origins', 'Allow image requests?');
  String get imageReaderOriginsHint => _text(
    'imageReader.originsHint',
    'Only the websites below can load images during this reading session. They can see your network address and which pages you request. Saved progress stays unchanged.',
  );
  String get imageReaderSourceLayout =>
      _text('imageReader.sourceLayout', 'Use chapter layout');
  String get imageReaderAccessExpired => _text(
    'imageReader.accessExpired',
    'Access has ended. Reopen this book to review access again.',
  );
  String get imageReaderChoose =>
      _text('imageReader.choose', 'Choose a chapter to read online.');
  String get imageReaderProgressError => _text(
    'imageReader.progressError',
    'Could not save your place. Reopen this book and try again.',
  );
  String get imageReaderProgressLoadError => _text(
    'imageReader.progressLoadError',
    'Saved positions are unavailable. You can still read without saving.',
  );
  String get imageReaderPositionMoved => _text(
    'imageReader.positionMoved',
    'The saved page is no longer available. This chapter will open at the beginning.',
  );
  String get imageReaderOriginsLinkedHint => _text(
    'imageReader.originsLinkedHint',
    'Only the websites below can load images during this session. They can see your network address and which pages you request. Illustrated progress and bookmarks stay on this device, separate from text reading.',
  );
  String get imageReaderLookupTitle =>
      _text('imageReader.lookupTitle', 'Allow chapter and page lists?');
  String get imageReaderLookupHint => _text(
    'imageReader.lookupHint',
    'During this session the reader will ask these sites for the chapter list and for the list of pages in each chapter you open. It starts with your saved chapter or the first chapter. These sites can see your IP address and what you select. Images require separate approval.',
  );
  String get imageReaderLoadChapters =>
      _text('imageReader.loadChapters', 'Allow and load chapters');
  String get imageReaderLookupRetry =>
      _text('imageReader.lookupRetry', 'Allow and retry');
  String get imageReaderLoadingChapters =>
      _text('imageReader.loadingChapters', 'Loading the chapter list…');
  String get imageReaderLoadingPages =>
      _text('imageReader.loadingPages', 'Loading the page list…');
  String get imageReaderLookupExpired => _text(
    'imageReader.lookupExpired',
    'Access to the chapter list has ended. Review these websites again to continue.',
  );
  String get imageReaderTwoPages =>
      _text('imageReader.twoPages', 'Two pages in landscape');
  String imageReaderSpread(int first, int last, int total) => _text(
    'imageReader.spread',
    'Pages {0} and {1} of {2}',
    [formatNumber(first), formatNumber(last), formatNumber(total)],
  );
  String get imageReaderPreviousSpread =>
      _text('imageReader.previousSpread', 'Previous spread');
  String get imageReaderNextSpread =>
      _text('imageReader.nextSpread', 'Next spread');
  String get imageReaderJump => _text('imageReader.jump', 'Go to page');
  String get imageReaderNumber => _text('imageReader.number', 'Page number');
  String imageReaderRange(int total) => _text(
    'imageReader.range',
    'Enter a page from 1 to {0}.',
    [formatNumber(total)],
  );
  String get imageReaderScreenUp =>
      _text('imageReader.screenUp', 'Scroll up one screen');
  String get imageReaderScreenDown =>
      _text('imageReader.screenDown', 'Scroll down one screen');
}
