part of 'app_strings.dart';

extension SourcePreferenceStrings on AppStrings {
  String get sourcePreferenceHint => _text(
    'sourcePreference.hint',
    'The source can read these settings. Never enter passwords or access tokens here.',
  );
  String get sourcePreferenceRequired =>
      _text('sourcePreference.required', 'Required');
  String get sourcePreferenceInvalid =>
      _text('sourcePreference.invalid', 'Check the value and try again.');
  String get sourcePreferenceNone => _text(
    'sourcePreference.none',
    'No settings are available for this source.',
  );
  String get sourcePreferenceStale => _text(
    'sourcePreference.stale',
    'The source settings changed. Refresh and try again.',
  );
  String get sourcePreferenceLogin => _text(
    'sourcePreference.login',
    'Manage temporary website cookies. This doesn’t sign you in.',
  );
  String get sourcePreferenceSecret => _text(
    'sourcePreference.secret',
    'Review a temporary access token. The source cannot read it.',
  );
  String get sourcePreferenceAccessUnavailable => _text(
    'sourcePreference.accessUnavailable',
    'Website access is unavailable for this source.',
  );
  String sourcePreferenceChoices(int v0) => _text(
    'sourcePreference.choices',
    'Maximum selections · {0}',
    [formatNumber(v0)],
  );
  String sourcePlaybackService(int slot) => _text(
    'sourcePreference.playbackService',
    'Playback service {0}',
    [formatNumber(slot)],
  );
  String get sourcePlaybackSetup => _text(
    'sourcePreference.playbackSetup',
    'No playback service is set up. Add a compatible service in Source '
        'settings to look for streams.',
  );
  String sourcePlaybackMedia(int slot) => _text(
    'sourcePreference.playbackMedia',
    'Media and subtitle sites for service {0}',
    [formatNumber(slot)],
  );
  String get sourcePlaybackManifestHint => _text(
    'sourcePreference.playbackManifestHint',
    'Enter a public HTTPS address ending in /manifest.json without a query, '
        'password or token. Changing it clears this service’s media sites.',
  );
  String get sourcePlaybackMediaHint => _text(
    'sourcePreference.playbackMediaHint',
    'Optional. Separate HTTPS sites with commas. Omit paths and credentials. '
        'Leave blank to use only the service’s own site.',
  );
  String sourcePlaybackManifestReview(String manifest) => _text(
    'sourcePreference.playbackManifestReview',
    'To find streams, Omnira sends the selected movie or episode ID to this '
        'service. It can also receive media and subtitle requests. Use only '
        'media you have permission to watch. Never include credentials.\n\n{0}',
    ['\u2066$manifest\u2069'],
  );
  String sourcePlaybackMediaReview(String manifest, String sites) => _text(
    'sourcePreference.playbackMediaReview',
    'Allow these sites to receive media and subtitle requests? Only approve '
        'sites you trust for media you can legally watch. Never include '
        'credentials.\n\nPlayback service\n{0}\n\nMedia and subtitle sites\n{1}',
    ['\u2066$manifest\u2069', '\u2066$sites\u2069'],
  );
}
