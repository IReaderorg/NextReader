part of 'app_strings.dart';

extension SyncConfigStrings on AppStrings {
  String get syncConfigStale => _text(
    'syncConfig.stale',
    'These settings changed in another window. Reload the latest settings and discard unsaved changes?',
  );
  String get syncConfigReview => _text(
    'syncConfig.review',
    'Some saved project settings are incomplete or conflict. Enter the URL and public key again, import a configuration or clear the projects to resume sync.',
  );
  String get syncConfigReplace => _text(
    'syncConfig.replace',
    'This will replace all separate project settings with the single project shown here. Continue?',
  );
  String get syncConfigImportReplace => _text(
    'syncConfig.importReplace',
    'Paste IReader JSON or properties. Importing replaces all saved Supabase projects.',
  );
  String get syncConfigCopy => _text(
    'syncConfig.copy',
    'Copy the sign-in project URL and public key to the clipboard? The export omits separate service projects.',
  );
  String syncConfigRouting(String url) => _text(
    'syncConfig.routing',
    'Sign-in uses {0}. Services can use separate projects.',
    [url],
  );
  String get syncConfigSingleUrl =>
      _text('syncConfig.singleUrl', 'Single project URL');
  String get syncConfigKeepKey => _text(
    'syncConfig.keepKey',
    'Leave blank to keep the saved key for this URL. A different URL needs a new key.',
  );
  String get syncConfigOrigin => _text(
    'syncConfig.origin',
    'This service uses a different project from sign-in. Use the same project in Sync & Cloud Backup for private data and posting.',
  );
  String get syncConfigService => _text(
    'syncConfig.service',
    'Could not complete the community request. Check your connection and try again.',
  );
  String get syncConfigChapterLoad =>
      _text('syncConfig.chapterLoad', 'Could not load chapters');
  String get syncConfigAdmin =>
      _text('syncConfig.admin', 'Admin tools unavailable');
  String get syncConfigSignIn =>
      _text('syncConfig.signIn', 'Sign in to your Supabase account first.');
  String get syncConfigAdminOnly => _text(
    'syncConfig.adminOnly',
    'Sign in with a Supabase administrator account.',
  );

  String syncCommunityFailure(String code) => switch (code) {
    'syncConfig.origin' => syncConfigOrigin,
    'syncConfig.review' => syncConfigReview,
    'syncConfig.unconfigured' => cloudProjectHint,
    'syncConfig.storage' => cloudStorage,
    'syncConfig.signIn' => syncConfigSignIn,
    'syncConfig.adminOnly' => syncConfigAdminOnly,
    _ => syncConfigService,
  };
}
