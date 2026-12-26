part of 'app_strings.dart';

extension RepoReleaseStrings on AppStrings {
  String get repoReleasePolicy =>
      _text('repoRelease.policy', 'Repository trust and updates');
  String get repoReleasePolicyHint => _text(
    'repoRelease.policyHint',
    'Confirm the public key with the publisher first. A mirror must use the same signing key.',
  );
  String get repoReleasePrimary =>
      _text('repoRelease.primary', 'Primary index');
  String get repoReleaseMirror =>
      _text('repoRelease.mirror', 'Mirror index (optional)');
  String get repoReleaseKey =>
      _text('repoRelease.key', 'Ed25519 public key (64 hex characters)');
  String get repoReleaseUnpin => _text(
    'repoRelease.unpin',
    'Removing the key allows unsigned releases. Remove the mirror too.',
  );
  String get repoReleaseChannel =>
      _text('repoRelease.channel', 'Release channel');
  String get repoReleaseStable => _text('repoRelease.stable', 'Stable');
  String get repoReleaseBeta => _text('repoRelease.beta', 'Beta');
  String get repoReleaseDevelopment =>
      _text('repoRelease.development', 'Development');
  String get repoReleaseInherit =>
      _text('repoRelease.inherit', 'Repository default');
  String get repoReleasePackage =>
      _text('repoRelease.package', 'Package settings');
  String get repoReleaseReview => _text('repoRelease.review', 'Review updates');
  String get repoReleaseHold =>
      _text('repoRelease.hold', 'Hold installed version');
  String get repoReleaseHeld =>
      _text('repoRelease.held', 'Updates paused for this package.');
  String get repoReleaseApply =>
      _text('repoRelease.apply', 'Review repository settings');
  String get repoReleaseSaved =>
      _text('repoRelease.saved', 'Repository settings saved.');
  String get repoReleaseSigned =>
      _text('repoRelease.signed', 'Signature verified');
  String get repoReleaseUnsigned =>
      _text('repoRelease.unsigned', 'No signing key pinned');
  String get repoReleaseUnchanged =>
      _text('repoRelease.unchanged', 'Index unchanged');
  String get repoReleasePrevious =>
      _text('repoRelease.previous', 'Previous version');
  String get repoReleaseCompatible =>
      _text('repoRelease.compatible', 'Compatible');
  String get repoReleaseIncompatible => _text(
    'repoRelease.incompatible',
    'This version can’t be installed. Check the app version, required packages and rollback availability.',
  );
  String get repoReleaseDependencies =>
      _text('repoRelease.dependencies', 'Required packages');
  String get repoReleaseReplacements =>
      _text('repoRelease.replacements', 'Suggested replacements');
  String get repoReleaseMaintenance =>
      _text('repoRelease.maintenance', 'Maintenance');
  String get repoReleaseChanges => _text('repoRelease.changes', 'Changelog');
  String get repoReleaseScreenshots =>
      _text('repoRelease.screenshots', 'Screenshots');
  String get repoReleaseScreenshot =>
      _text('repoRelease.screenshot', 'Load screenshot');
  String get repoReleaseScreenshotHint => _text(
    'repoRelease.screenshotHint',
    'Contact this repository to load the selected screenshot?',
  );
  String get repoReleaseExpired => _text(
    'repoRelease.expired',
    'This review expired. Refresh the repository and review the release again.',
  );
  String get repoReleaseInvalid => _text(
    'repoRelease.invalid',
    'Check the repository, public key and channel settings.',
  );
  String get repoReleaseSignature => _text(
    'repoRelease.signature',
    'Signature verification failed. Check the publisher’s signing key.',
  );
  String get repoReleaseIntegrity =>
      _text('repoRelease.integrity', 'The package failed its integrity check.');
  String get repoReleaseLimit => _text(
    'repoRelease.limit',
    'The repository exceeded the supported limits.',
  );
  String get repoReleaseUnavailable =>
      _text('repoRelease.unavailable', 'Could not read repository settings.');
  String repoReleaseSequence(String v0) =>
      _text('repoRelease.sequence', 'Index revision · {0}', [v0]);
  String get repoReleaseActive => _text('repoRelease.active', 'Active');
  String get repoReleaseMaintained =>
      _text('repoRelease.maintained', 'Maintenance only');
  String get repoReleaseArchived => _text('repoRelease.archived', 'Archived');
  String get repoReleasePinHint => _text(
    'repoRelease.pinHint',
    'Saving settings will also save this repository.',
  );
  String get repoReleaseContact => _text(
    'repoRelease.contact',
    'Check these enabled repositories for available sources?',
  );
  String get repoReleaseHeldHint => _text(
    'repoRelease.heldHint',
    'Held packages keep their installed version until you resume reviews.',
  );
}
