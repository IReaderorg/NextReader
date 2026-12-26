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
}
