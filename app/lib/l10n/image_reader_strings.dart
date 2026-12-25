part of 'app_strings.dart';

extension ImageReaderStrings on AppStrings {
  String get imageReaderOpen =>
      _text('imageReader.open', 'View illustrated pages');
  String get imageReaderText =>
      _text('imageReader.text', 'Return to text');
  String get imageReaderMode =>
      _text('imageReader.mode', 'Page layout');
  String get imageReaderLtr =>
      _text('imageReader.ltr', 'Left to right');
  String get imageReaderRtl =>
      _text('imageReader.rtl', 'Right to left');
  String get imageReaderWebtoon =>
      _text('imageReader.webtoon', 'Vertical strip');
  String get imageReaderPrevious =>
      _text('imageReader.previous', 'Previous page');
  String imageReaderPage(int current, int total) =>
      _text('imageReader.page', 'Page {0} of {1}', [formatNumber(current), formatNumber(total)]);
  String get imageReaderOnline =>
      _text('imageReader.online', 'Read illustrated chapters online');
  String get imageReaderOrigins =>
      _text('imageReader.origins', 'Allow image requests?');
  String get imageReaderOriginsHint =>
      _text('imageReader.originsHint', 'Only the websites below can load images during this reading session. They can see your network address and which pages you request. Saved progress stays unchanged.');
  String get imageReaderSourceLayout =>
      _text('imageReader.sourceLayout', 'Use chapter layout');
  String get imageReaderAccessExpired =>
      _text('imageReader.accessExpired', 'Access has ended. Reopen this book to review access again.');
  String get imageReaderChoose =>
      _text('imageReader.choose', 'Choose a chapter to read online.');
  String get imageReaderProgressError =>
      _text('imageReader.progressError', 'Could not save your place. Reopen this book and try again.');
  String get imageReaderProgressLoadError =>
      _text('imageReader.progressLoadError', 'Saved positions are unavailable. You can still read without saving.');
  String get imageReaderPositionMoved =>
      _text('imageReader.positionMoved', 'The saved page is no longer available. This chapter will open at the beginning.');
  String get imageReaderOriginsLinkedHint =>
      _text('imageReader.originsLinkedHint', 'Only the websites below can load images during this session. They can see your network address and which pages you request. Illustrated progress and bookmarks stay on this device, separate from text reading.');
}
