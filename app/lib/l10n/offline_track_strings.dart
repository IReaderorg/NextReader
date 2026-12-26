part of 'app_strings.dart';

extension OfflineTrackStrings on AppStrings {
  String get offlineTrackManage =>
      _text('offlineTrack.manage', 'Manage saved subtitles');
  String get offlineTrackAdd => _text('offlineTrack.add', 'Add subtitle track');
  String offlineTrackLabel(String v0, String v1) =>
      _text('offlineTrack.label', 'Track {0} · {1}', [v0, v1]);
  String offlineTrackPrimary(String v0) =>
      _text('offlineTrack.primary', 'Track {0} · Primary', [v0]);
  String offlineTrackHint(String v0, String v1) => _text(
    'offlineTrack.hint',
    '{0} of {1} tracks saved. Manage personal subtitle files separately in the player.',
    [v0, v1],
  );
  String offlineTrackReplaceLabel(String v0) =>
      _text('offlineTrack.replaceLabel', 'Replace {0}', [v0]);
  String offlineTrackRemoveLabel(String v0) =>
      _text('offlineTrack.removeLabel', 'Remove {0}', [v0]);
  String get offlineTrackRemove =>
      _text('offlineTrack.remove', 'Remove subtitle track?');
  String offlineTrackRemoveConsent(String v0, String v1) => _text(
    'offlineTrack.removeConsent',
    'Remove “{0}” from “{1}”? The media file and other subtitles will stay on this device.',
    [v0, v1],
  );
  String offlineTrackReplaceConsent(
    String v0,
    String v1,
    String v2,
    String v3,
  ) => _text(
    'offlineTrack.replaceConsent',
    'Replace “{0}” with “{1}” from {2} for “{3}”? The site will receive your IP address. Other tracks will stay on this device.',
    [v0, v1, v2, v3],
  );
  String offlineTrackRemoved(String v0) =>
      _text('offlineTrack.removed', 'Removed “{0}” from this download.', [v0]);
  String get offlineTrackDuplicate => _text(
    'offlineTrack.duplicate',
    'These subtitles are already saved for this download.',
  );
  String get offlineTrackChanged => _text(
    'offlineTrack.changed',
    'The selection changed. Open the saved subtitles again to review the current tracks.',
  );
  String get offlineTrackLegacy => _text(
    'offlineTrack.legacy',
    'Update the reader server to manage saved subtitle tracks.',
  );
}
