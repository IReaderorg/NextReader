part of 'app_strings.dart';

extension ReaderBackdropStrings on AppStrings {
  String get readerBackdropPick => _text('readerBackdrop.pick', 'Choose photo');
  String get readerBackdropPrepare =>
      _text('readerBackdrop.prepare', 'Prepare preview');
  String get readerBackdropTitle =>
      _text('readerBackdrop.title', 'Background image');
  String get readerBackdropChoose =>
      _text('readerBackdrop.choose', 'Choose a photo from this device');
  String get readerBackdropReplace =>
      _text('readerBackdrop.replace', 'Replace the saved photo');
  String get readerBackdropRemove =>
      _text('readerBackdrop.remove', 'Remove background image');
  String get readerBackdropConfirmRemove => _text(
    'readerBackdrop.confirmRemove',
    'Remove the saved background for all books in this library? The original photo stays on your device.',
  );
  String get readerBackdropDamaged => _text(
    'readerBackdrop.damaged',
    'The saved image cannot be displayed. Remove its copy from this library?',
  );
  String get readerBackdropPreview => _text(
    'readerBackdrop.preview',
    'Use this image behind the text in all books in this library?',
  );
  String get readerBackdropServer => _text(
    'readerBackdrop.server',
    'To prepare a preview, NextReader sends the photo you choose and its metadata to your local server.',
  );
  String get readerBackdropResume => _text(
    'readerBackdrop.resume',
    'Prepare a preview of the photo you selected?',
  );
  String get readerBackdropUnavailable => _text(
    'readerBackdrop.unavailable',
    'Available in the app or with the local NextReader server.',
  );
  String get readerBackdropHidden => _text(
    'readerBackdrop.hidden',
    'Background images are hidden in E-Ink, OLED and high contrast.',
  );
  String readerBackdropLimits(int mebibytes, int side, int pixels) => _text(
    'readerBackdrop.limits',
    'Choose a still PNG or JPEG up to {0} MiB, with up to {1} pixels per side and {2} pixels in total.',
    [formatNumber(mebibytes), formatNumber(side), formatNumber(pixels)],
  );
  String get readerBackdropConflict => _text(
    'readerBackdrop.conflict',
    'The background changed. Check the latest copy before trying again.',
  );
  String get readerBackdropFailed => _text(
    'readerBackdrop.failed',
    'Could not open or save the background. Retry to check the saved copy.',
  );
}
