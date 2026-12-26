part of 'app_strings.dart';

extension SourceStrings on AppStrings {
  String get sourceRecoverySetUnverified => _text(
    'sourceRecovery.setUnverified',
    'Could not confirm all package changes. Reopen Sources and review the installed versions before trying again.',
  );
  String get sourceRecoveryInstallConflict => _text(
    'sourceRecovery.installConflict',
    'These packages have conflicting requirements. Check the required versions before installing them together.',
  );
  String get sourceRecoveryReview =>
      _text('sourceRecovery.review', 'Review rollback');
  String get sourceRecoverySetTitle =>
      _text('sourceRecovery.setTitle', 'Restore previous package versions');
  String get sourceRecoverySetHint => _text(
    'sourceRecovery.setHint',
    'Review each version and its permissions. These packages will change together using files on this device.',
  );
  String get sourceRecoveryDetachWarning => _text(
    'sourceRecovery.detachWarning',
    'Packages marked for removal were added with this update. Removing them clears their cookies. Settings and saved books stay on this device.',
  );
  String get sourceRecoveryCurrent =>
      _text('sourceRecovery.current', 'Installed now');
  String get sourceRecoveryPrevious =>
      _text('sourceRecovery.previous', 'After rollback');
  String get sourceRecoveryDetach =>
      _text('sourceRecovery.detach', 'This package will be removed.');
  String get sourceRecoverySetDone =>
      _text('sourceRecovery.setDone', 'Package rollback complete.');
  String get sourceRecoveryDependencyConflict => _text(
    'sourceRecovery.dependencyConflict',
    'Another installed package needs this source. Update or remove the dependent package first.',
  );
  String get sourceTimeout => _text(
    'source.timeout',
    'The source took too long to respond. Check your connection and try again.',
  );
  String get sourceLimit => _text(
    'source.limit',
    'This request exceeds the source limits. Try a smaller selection or another source.',
  );
  String get sourceAuthentication => _text(
    'source.authentication',
    'Sign in on the source website to access this content.',
  );
  String get sourceVerificationRequired => _text(
    'source.verificationRequired',
    'Complete verification on the source website to continue.',
  );
  String get sourceRateLimited => _text(
    'source.rateLimited',
    'The source is limiting requests. Wait a while before trying again.',
  );
  String get sourceRemoved =>
      _text('source.removed', 'The source has removed this content.');
  String get sourceContentUnavailable => _text(
    'source.contentUnavailable',
    'This content is currently unavailable from the source.',
  );
  String get sourceSubscription => _text(
    'source.subscription',
    'A subscription on the source website is required for this content.',
  );
  String get sourceRegion => _text(
    'source.region',
    'The source does not offer this content in your region.',
  );
  String get sourceStaleModule => _text(
    'source.staleModule',
    'The installed source has changed. Reopen it before continuing.',
  );
  String get sourceInvalidResponse => _text(
    'source.invalidResponse',
    'The source returned an invalid response. Check for a source update.',
  );
  String get sourceUnsupportedFormat => _text(
    'source.unsupportedFormat',
    'This content format is not supported.',
  );
  String get sourcePermissionDenied => _text(
    'source.permissionDenied',
    'The source does not have permission for this action.',
  );
  String get sourceOpenSite => _text('source.openSite', 'Open source website');
  String get sourceIncompatible => _text(
    'source.incompatible',
    'This source requires a newer app or a different version of the source.',
  );
  String get sourceRollbackUnavailable => _text(
    'source.rollbackUnavailable',
    'No previous version is available for this source.',
  );
  String get sourceRollbackInvalid => _text(
    'source.rollbackInvalid',
    'The previous version could not be restored. Your installed version is unchanged.',
  );
  String get sourceRollback =>
      _text('source.rollback', 'Restore previous version');
  String get sourceRollbackReview => _text(
    'source.rollbackReview',
    'Review this version and its permissions before restoring it. Saved books and reading progress stay on this device.',
  );
  String get sourceRollbackDone =>
      _text('source.rollbackDone', 'Previous source version restored.');
  String get sourceAccess => _text('source.access', 'Website permissions');
  String get sourceAccessHint => _text(
    'source.accessHint',
    'Approve access for this source version and website for up to 30 minutes. Locking, incognito mode, changing or disabling the source, or closing the app clears access.',
  );
  String get sourceAccessWrites =>
      _text('source.accessWrites', 'Allow changes on this website');
  String get sourceAccessWritesHint => _text(
    'source.accessWritesHint',
    'Allow POST, PUT, PATCH and DELETE requests. These can change or remove information on your account.',
  );
  String get sourceAccessCookies =>
      _text('source.accessCookies', 'Use session cookies');
  String get sourceAccessCookiesHint => _text(
    'source.accessCookiesHint',
    'Keep cookies in memory for this source only.',
  );
  String get sourceAccessToken =>
      _text('source.accessToken', 'Use a bearer token');
  String get sourceAccessReplacement =>
      _text('source.accessReplacement', 'Replacement token (optional)');
  String get sourceAccessReplacementHint => _text(
    'source.accessReplacementHint',
    'Used only if the website rejects the first token with HTTP 401.',
  );
  String get sourceAccessTokenPresent => _text(
    'source.accessTokenPresent',
    'A token is active. Enter it again or provide a new one to keep token access when saving.',
  );
  String get sourceAccessClearToken =>
      _text('source.accessClearToken', 'Remove the current token');
  String get sourceAccessNative => _text(
    'source.accessNative',
    'Token access is available only in the installed app.',
  );
  String get sourceAccessReview =>
      _text('source.accessReview', 'Review website permissions');
  String get sourceAccessRevoke =>
      _text('source.accessRevoke', 'Revoke access to this website');
  String get sourceAccessPrivate => _text(
    'source.accessPrivate',
    'Unlock the app and leave incognito mode to change website permissions.',
  );
  String get sourceAccessSaved =>
      _text('source.accessSaved', 'Website permissions updated.');
  String get sourceAccessInvalid =>
      _text('source.accessInvalid', 'Check the token and try again.');
  String get sourceAccessEvents =>
      _text('source.accessEvents', 'Receive website events');
  String get sourceAccessEventsHint => _text(
    'source.accessEventsHint',
    'Allow short, anonymous event streams while using this source.',
  );
  String get sourceAccessSockets =>
      _text('source.accessSockets', 'Receive WebSocket messages');
  String get sourceAccessSocketsHint => _text(
    'source.accessSocketsHint',
    'Allow anonymous, read-only connections for up to five seconds while you use this source.',
  );
}
