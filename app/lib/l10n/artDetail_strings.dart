part of 'app_strings.dart';

extension ArtDetailStrings on AppStrings {
  String get artDetailLoad => _text('artDetail.load', 'Load image');
  String artDetailApproval(String value) => _text(
    'artDetail.approval',
    'Load a larger image from {0}? The host can see the request and the network address of the device running NextReader.',
    [value],
  );
  String get artDetailSave => _text('artDetail.save', 'Save PNG');
  String get artDetailShare =>
      _text('artDetail.share', 'Share artwork details');
  String get artDetailFeatured =>
      _text('artDetail.featured', 'Featured artwork');
  String get artDetailGeneration =>
      _text('artDetail.generation', 'AI model and prompt');
  String get artDetailAnonymous => _text('artDetail.anonymous', 'Anonymous');
  String get artDetailZoomOut => _text('artDetail.zoomOut', 'Zoom out');
  String get artDetailZoomIn => _text('artDetail.zoomIn', 'Zoom in');
  String get artDetailResetZoom => _text('artDetail.resetZoom', 'Reset zoom');
  String artDetailZoomPercent(String value) =>
      _text('artDetail.zoomPercent', '{0}%', [value]);
  String get artDetailReport => _text('artDetail.report', 'Report artwork');
  String artDetailReportHint(String value) => _text(
    'artDetail.reportHint',
    'Choose a reason for reporting the artwork of {0}. Your account, the artwork ID and the reason will go to the community moderators.',
    [value],
  );
  String get artDetailNotAi => _text('artDetail.notAi', 'Not AI-generated');
  String get artDetailInappropriate =>
      _text('artDetail.inappropriate', 'Inappropriate content');
  String get artDetailWrongBook =>
      _text('artDetail.wrongBook', 'Wrong character or book');
  String get artDetailCopyright =>
      _text('artDetail.copyright', 'Copyright violation');
  String get artDetailSpam => _text('artDetail.spam', 'Spam');
  String get artDetailOther => _text('artDetail.other', 'Other');
  String get artDetailReason =>
      _text('artDetail.reason', 'Reason (up to 512 bytes)');
  String get artDetailSendReport =>
      _text('artDetail.sendReport', 'Send report');
  String get artDetailReported => _text('artDetail.reported', 'Report sent');
}
