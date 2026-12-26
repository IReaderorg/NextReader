part of 'app_strings.dart';

extension OfflineCaptionStrings on AppStrings {
  String get offlineCaptionDownload =>
      _text('offlineCaption.download', 'Save subtitles offline');
  String get offlineCaptionReplace =>
      _text('offlineCaption.replace', 'Replace saved subtitles');
  String offlineCaptionTrack(String v0) =>
      _text('offlineCaption.track', 'Track {0}', [v0]);
  String offlineCaptionConsent(String v0, String v1, String v2) => _text(
    'offlineCaption.consent',
    'Download “{0}” subtitles from {1} for “{2}”? The site will receive your IP address.',
    [v0, v1, v2],
  );
  String offlineCaptionReplaceConsent(
    String v0,
    String v1,
    String v2,
    String v3,
  ) => _text(
    'offlineCaption.replaceConsent',
    'Replace “{0}” with “{1}” subtitles from {2} for “{3}”? The site will receive your IP address. Only one subtitle track is kept offline.',
    [v0, v1, v2, v3],
  );
  String offlineCaptionTimelineConsent(String v0) => _text(
    'offlineCaption.timelineConsent',
    'Download this selection from {0}? It will use device storage and include available timeline markers and the timed transcript. You can save a subtitle track separately.',
    [v0],
  );
  String get offlineCaptionTimeline =>
      _text('offlineCaption.timeline', 'Timeline saved');
  String offlineCaptionSaved(String v0) => _text(
    'offlineCaption.saved',
    'Saved “{0}” subtitles for offline playback.',
    [v0],
  );
  String get offlineCaptionFailed => _text(
    'offlineCaption.failed',
    'Could not save subtitles. Try again or choose another track.',
  );
}
