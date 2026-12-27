part of 'app_strings.dart';

extension VideoRedirectStrings on AppStrings {
  String get videoRedirectReview =>
      _text('videoRedirect.review', 'Review redirect');
  String videoRedirectConsent(String origin) => _text(
    'videoRedirect.consent',
    'Allow this site to receive requests for the selected playback, including subtitles and permitted downloads? It will see your IP address. Permission lasts only for this playback session.\n\n{0}',
    ['\u2066$origin\u2069'],
  );
  String get videoRedirectAllow =>
      _text('videoRedirect.allow', 'Allow for this session');
  String get videoRedirectNone =>
      _text('videoRedirect.none', 'No redirect is waiting for approval.');
  String get videoRedirectRetry =>
      _text('videoRedirect.retry', 'Redirect approved. Try the action again.');
}
