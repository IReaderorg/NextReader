part of 'app_strings.dart';

extension SafeErrorStrings on AppStrings {
  String get safeSourceIllustratedChapter => _text(
    'safeErrors.sourceIllustratedChapter',
    'This chapter contains images. Download it to read the complete chapter.',
  );
  String get safeInvalidSource => _text(
    'safeErrors.invalidSource',
    'The source ID is invalid. Select an installed source.',
  );
  String get safeSourceFailed => _text(
    'safeErrors.sourceFailed',
    'Could not finish this action. Check the source and try again.',
  );
  String safeSourceProblem(String name, String issue) => _text(
    'safeErrors.sourceProblem',
    '{0} · {1}',
    ['\u2068$name\u2069', issue],
  );
  String get safeSourceBusy => _text(
    'safeErrors.sourceBusy',
    'Another source update is in progress. Try again when it finishes.',
  );
  String get safeSourceRating => _text(
    'safeErrors.sourceRating',
    'Remove the previous edition before changing the content rating.',
  );
  String get safeSourceOriginReplacement => _text(
    'safeErrors.sourceOriginReplacement',
    'Remove the previous edition before changing the source website.',
  );
  String get safeSourceOrigin => _text(
    'safeErrors.sourceOrigin',
    'This book belongs to a different source website.',
  );
  String get safeSourceDowngrade => _text(
    'safeErrors.sourceDowngrade',
    'A newer version of this source is already installed.',
  );
  String get safeSourceLink => _text(
    'safeErrors.sourceLink',
    'Enter a public HTTPS index URL without credentials or a fragment.',
  );
  String get safeSourceList => _text(
    'safeErrors.sourceList',
    'This listing is unavailable. Try another list or search by title.',
  );
  String get safeSourceCopyLimit => _text(
    'safeErrors.sourceCopyLimit',
    'Select fewer chapters. Each saved copy can be up to 12 MB.',
  );
  String get safeSourceFileLimit =>
      _text('safeErrors.sourceFileLimit', 'File exceeds the size limit.');
  String get safeSourcePreview => _text(
    'safeErrors.sourcePreview',
    'External sources are unavailable in this preview. Open the full app to use them.',
  );
  String get safeSourceNoLink =>
      _text('safeErrors.sourceNoLink', 'This book no longer has a source.');
  String get safeSourceMissing => _text(
    'safeErrors.sourceMissing',
    'This chapter is missing from the selected source.',
  );
  String get safeSourceRemove => _text(
    'safeErrors.sourceRemove',
    'Only chapters still available from the active source can be removed.',
  );
  String get safeSourceBackupMissing => _text(
    'safeErrors.sourceBackupMissing',
    'Chapter text is missing from the backup.',
  );
  String get safeSourceReadTitle =>
      _text('safeErrors.sourceReadTitle', 'Couldn’t open chapter');
  String get safeSourceReadRetry =>
      _text('safeErrors.sourceReadRetry', 'Try opening this chapter again.');
  String get safeSourceSettingsRead => _text(
    'safeErrors.sourceSettingsRead',
    'Could not read the settings for this source. Try again.',
  );
  String get safeSourceSettingsSave => _text(
    'safeErrors.sourceSettingsSave',
    'Could not save this setting. Check the source and try again.',
  );
  String get safeRepoName =>
      _text('safeErrors.repoName', 'Enter a name of up to 80 characters.');
  String get safeRepoRead => _text(
    'safeErrors.repoRead',
    'Could not read the saved repositories. Try loading them again.',
  );
  String get safeRepoSave => _text(
    'safeErrors.repoSave',
    'Could not save the repository list. Check available storage and try again.',
  );
  String get safeRepoLimit =>
      _text('safeErrors.repoLimit', 'Remove a repository before adding more.');
  String get safeRepoDuplicate =>
      _text('safeErrors.repoDuplicate', 'This repository is already saved.');
  String get safeRepoChanged =>
      _text('safeErrors.repoChanged', 'The repository changed. Open it again.');
  String get safeRepoBusy => _text(
    'safeErrors.repoBusy',
    'Another repository change is in progress. Try again when it finishes.',
  );
  String get safeRepoUnavailable => _text(
    'safeErrors.repoUnavailable',
    'This repository is unavailable or already refreshing.',
  );
  String get safeMigrationTarget => _text(
    'safeErrors.migrationTarget',
    'Open this book in the Android or Windows app.',
  );
  String get safeMigrationSearch => _text(
    'safeErrors.migrationSearch',
    'Enter a book title and choose a source that supports search.',
  );
  String get safeMigrationMatch => _text(
    'safeErrors.migrationMatch',
    'Match at least one chapter before switching sources.',
  );
  String get safeMigrationApply => _text(
    'safeErrors.migrationApply',
    'The source or your book changed. Review your matches again.',
  );
  String get safeMigrationLoad => _text(
    'safeErrors.migrationLoad',
    'Unable to load these matches. Check your source and try again.',
  );
  String get safeVerifyFailed => _text(
    'safeErrors.verifyFailed',
    'Browser verification did not finish. Open the source and try again.',
  );
  String get safeVerifyNative => _text(
    'safeErrors.verifyNative',
    'Open this source in a Windows or Android app with an embedded browser to complete verification.',
  );
  String get safeVerifyCancelled => _text(
    'safeErrors.verifyCancelled',
    'Verification was cancelled. Open the source again to retry.',
  );
  String get safeVerifyTimeout => _text(
    'safeErrors.verifyTimeout',
    'Still verifying? Reload the page or tap Continue once the site is visible.',
  );
  String get safeVerifyChallenge => _text(
    'safeErrors.verifyChallenge',
    'Checking your browser. Complete any verification shown below.',
  );
  String get safeVerifyWaiting => _text(
    'safeErrors.verifyWaiting',
    'Waiting for the page content to appear…',
  );
  String get safeVerifyLoading =>
      _text('safeErrors.verifyLoading', 'Loading the page…');
  String get safeVerifyReady =>
      _text('safeErrors.verifyReady', 'Verified. Continuing…');
  String get safeVerifyResponse =>
      _text('safeErrors.verifyResponse', 'Waiting for the page to respond…');
  String get safeVerifyOpening =>
      _text('safeErrors.verifyOpening', 'Opening the verification page…');
  String get safeVerifyCancel =>
      _text('safeErrors.verifyCancel', 'Cancel verification');
  String get safeVerifyTitle =>
      _text('safeErrors.verifyTitle', 'Verify you are human');
  String get safeVerifyReload =>
      _text('safeErrors.verifyReload', 'Reload page');
  String get safeVerifyReloadFailed => _text(
    'safeErrors.verifyReloadFailed',
    'Could not reload the page. Check your connection and try again.',
  );
  String get safeVerifyCaptureFailed => _text(
    'safeErrors.verifyCaptureFailed',
    'Could not finish verification. Wait for the page to load, then tap Continue.',
  );
  String get sourceFetchPage =>
      _text('safeErrors.sourceFetchPage', 'Fetch page');
  String get sourceFetchPending => _text(
    'safeErrors.sourceFetchPending',
    'Return to the requested page and wait for its content to load before fetching it.',
  );
  String get sourceSessionConsent => _text(
    'safeErrors.sourceSessionConsent',
    'Sign in here, then select Continue to let Omnira use this session for this source only.',
  );
  String get safeVerifyInstructions => _text(
    'safeErrors.verifyInstructions',
    'Complete the check above. Omnira continues automatically when the site loads.',
  );
  String get safeVerifyNeedsBrowser => _text(
    'safeErrors.verifyNeedsBrowser',
    'Verification needs a native browser.',
  );
  String get safeVerifyOpenFailed => _text(
    'safeErrors.verifyOpenFailed',
    'Could not open the verification browser.',
  );
  String safeSettingsTitle(String name) =>
      _text('safeErrors.settingsTitle', '{0} settings', [name]);
  String get safeSettingsAdd => _text('safeErrors.settingsAdd', 'Add setting');
  String get safeSettingsEdit =>
      _text('safeErrors.settingsEdit', 'Edit setting');
  String get safeSettingsPreferences =>
      _text('safeErrors.settingsPreferences', 'Preferences');
  String get safeSettingsEmpty =>
      _text('safeErrors.settingsEmpty', 'No saved settings');
  String get safeSettingsHint => _text(
    'safeErrors.settingsHint',
    'Add a key and value for this WASM source.',
  );
  String get safeSettingsBlank => _text('safeErrors.settingsBlank', '(empty)');
  String get safeSettingsDetails =>
      _text('safeErrors.settingsDetails', 'Source details');
  String get safeSettingsOrigins =>
      _text('safeErrors.settingsOrigins', 'Approved origins');
  String get safeSettingsCovers =>
      _text('safeErrors.settingsCovers', 'Cover origins');
  String get safeSettingsDigest =>
      _text('safeErrors.settingsDigest', 'SHA-256');
  String get safeSettingsKey => _text('safeErrors.settingsKey', 'Key');
  String get safeSettingsKeyHint =>
      _text('safeErrors.settingsKeyHint', 'e.g. mirror_url');
  String get safeSettingsValue => _text('safeErrors.settingsValue', 'Value');
  String get safeSettingsValueHint => _text(
    'safeErrors.settingsValueHint',
    'Setting value (leave blank to clear)',
  );
  String get safeSettingsKeyProblem => _text(
    'safeErrors.settingsKeyProblem',
    'Enter a key between 1 and 128 characters.',
  );
  String get safeSettingsValueProblem => _text(
    'safeErrors.settingsValueProblem',
    'Keep the value within 4096 characters.',
  );
  String get safeLockBusy => _text(
    'safeErrors.lockBusy',
    'Please wait for the current request to finish.',
  );
  String get safeLockNeedsCode =>
      _text('safeErrors.lockNeedsCode', 'Set a PIN or password first.');
  String get safeLockDevice =>
      _text('safeErrors.lockDevice', 'Device authentication did not finish.');
  String get safeLockChanged => _text(
    'safeErrors.lockChanged',
    'The lock settings changed. Please try again.',
  );
  String get safeLockFirst =>
      _text('safeErrors.lockFirst', 'Unlock the app first.');
  String get safeLockCurrent =>
      _text('safeErrors.lockCurrent', 'Check your current PIN or password.');
  String get safeLockLength => _text(
    'safeErrors.lockLength',
    'Check the length of your PIN or password.',
  );
  String get safeLockCapture => _text(
    'safeErrors.lockCapture',
    'Screen capture protection is unavailable on this display.',
  );
  String get safeLockRead => _text(
    'safeErrors.lockRead',
    'Cannot read device security settings. Unlock your device and retry.',
  );
  String get safeLockSave => _text(
    'safeErrors.lockSave',
    'Cannot save the change. Check device storage and try again.',
  );
  String get safeLockVerify => _text(
    'safeErrors.lockVerify',
    'Could not verify your credentials. Please try again.',
  );
  String get safeLockCreate => _text(
    'safeErrors.lockCreate',
    'Could not set the new PIN or password. Try again.',
  );
  String get safeLockWrong =>
      _text('safeErrors.lockWrong', 'Check your PIN or password.');
  String get safeLockSkipCapture => _text(
    'safeErrors.lockSkipCapture',
    'Continue without capture protection',
  );
  String get safeLockNow => _text('safeErrors.lockNow', 'Lock now');
  String get safeWindowsHello =>
      _text('safeErrors.windowsHello', 'Windows Hello');
  String get safeWindowsSignIn =>
      _text('safeErrors.windowsSignIn', 'Use your Windows sign-in method');
  String get safeUnlockAdult => _text('safeErrors.unlockAdult', 'Unlock · 18+');
  String get safeCurrentPin => _text('safeErrors.currentPin', 'Current PIN');
  String get safeCurrentPassword =>
      _text('safeErrors.currentPassword', 'Current password');
  String get safeShowPin => _text('safeErrors.showPin', 'Show PIN');
  String get safeHidePin => _text('safeErrors.hidePin', 'Hide PIN');
  String get safeShowPassword =>
      _text('safeErrors.showPassword', 'Show password');
  String get safeHidePassword =>
      _text('safeErrors.hidePassword', 'Hide password');
  String safeLockRetry(int seconds) =>
      _plural('safeErrors.lockRetry', seconds, const {
        'one': 'Try again in {0} second.',
        'other': 'Try again in {0} seconds.',
      });
}
