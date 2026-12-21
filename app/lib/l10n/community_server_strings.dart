part of 'app_strings.dart';

extension CommunityServerStrings on AppStrings {
  String get communityServerTitle => _text(
    'communityServer.communityServerTitle',
    'Community backend server',
  );
  String get communityServerScope => _text(
    'communityServer.communityServerScope',
    'Sets the Supabase project for sign-in and community features. Shared translations use the separate Worker below.',
  );
  String communityServerProbe(String url) => _text(
    'communityServer.communityServerProbe',
    'Send the public key to {0} to check sign-in availability? This does not sign you in or save settings.',
    [url],
  );
  String get communityServerReached => _text(
    'communityServer.communityServerReached',
    'The sign-in service is available.',
  );
  String get communityServerUnavailable => _text(
    'communityServer.communityServerUnavailable',
    'Cannot reach the sign-in service. Check the URL, public key and connection.',
  );
}
