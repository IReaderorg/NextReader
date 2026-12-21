part of 'app_strings.dart';

extension SyncConfigStrings on AppStrings {
  String get syncManifestConflict => _text(
    'syncConfig.manifestConflict',
    'The cloud snapshot or library differs. NextReader left the snapshot untouched. Some book details may have synced. Retry without creating a snapshot.',
  );
  String get syncSetupGuide => _text(
    'syncConfig.setupGuide',
    'Setup guide and saved projects',
  );
  String get syncSetupDatabase => _text(
    'syncConfig.setupDatabase',
    'Use your existing IReader project. For a new project, follow supabase/schema.sql and the numbered migrations in the IReader repository. Review row security before syncing. Public access policies can expose your library.',
  );
  String get syncCopyRepository => _text(
    'syncConfig.copyRepository',
    'Copy IReader repository link',
  );
  String get syncSetupAccount => _text(
    'syncConfig.setupAccount',
    'Import your IReader configuration or save the project URL and public anon key. Never enter a service role key. Projects with private rows require signing in under Community with the same account on each device.',
  );
  String get syncSetupScope => _text(
    'syncConfig.setupScope',
    'Queue your reading positions and choose Sync Now. Send library details separately with Sync library. Chapter text and covers stay on this device.',
  );
  String get syncShareUrl => _text(
    'syncConfig.shareUrl',
    'Share saved URL only',
  );
  String get syncCopyUrl => _text(
    'syncConfig.copyUrl',
    'Copy saved URL',
  );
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
}
