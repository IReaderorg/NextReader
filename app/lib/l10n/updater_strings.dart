part of 'app_strings.dart';

extension UpdaterStrings on AppStrings {
  String get updaterTitle => _text('updater.updaterTitle', 'Updater');
  String get updaterConsent => _text(
    'updater.updaterConsent',
    'Check GitHub for new releases at most once a day while the app is visible. Nothing is installed automatically.',
  );
  String get updaterEnable => _text('updater.updaterEnable', 'Enable checks');
  String get updaterNotifications =>
      _text('updater.updaterNotifications', 'Show app update notifications');
  String get updaterHint => _text(
    'updater.updaterHint',
    'Show a notice on the home screen. Turning this off pauses automatic checks.',
  );
  String get updaterNotes => _text('updater.updaterNotes', 'Release notes');
  String get updaterSkip => _text('updater.updaterSkip', 'Skip this version');
  String get updaterLater =>
      _text('updater.updaterLater', 'Remind me in 7 days');
  String get updaterSaveFailed => _text(
    'updater.updaterSaveFailed',
    'Could not save your update preference.',
  );
  String get updaterReview => _text('updater.updaterReview', 'Review update');
  String get updaterDownloadAndroid => _text(
    'updater.updaterDownloadAndroid',
    'Download the Android update from GitHub. Omnira will verify it before you choose Install.',
  );
  String get updaterDownloadWindows => _text(
    'updater.updaterDownloadWindows',
    'Download the portable Windows update from GitHub. You can install it in a new folder and keep this copy.',
  );
  String get updaterIos => _text(
    'updater.updaterIos',
    'iOS requires a signed update. If you installed Omnira yourself, sign the new IPA and install it with the same signing identity and app ID. Keep the existing app to preserve its data.',
  );
  String get updaterManual => _text(
    'updater.updaterManual',
    'In-app installation is unavailable on this platform. Use your original installation method to update Omnira.',
  );
  String get updaterCheckingPackage => _text(
    'updater.updaterCheckingPackage',
    'Downloading and verifying the update…',
  );
  String get updaterVerified => _text(
    'updater.updaterVerified',
    'Signature and file verified. Choose Install to continue with Android. You’ll need to confirm the update there.',
  );
  String get updaterInstallWindows => _text(
    'updater.updaterInstallWindows',
    'Signature and file verified. Choose Install, then select a local folder for the new portable copy.',
  );
  String get updaterPreparing =>
      _text('updater.updaterPreparing', 'Preparing installation…');
  String get updaterConfirmAndroid => _text(
    'updater.updaterConfirmAndroid',
    'Android opened the installer. If you cancelled, check for updates again to retry.',
  );
  String get updaterPortableReady => _text(
    'updater.updaterPortableReady',
    'The portable copy is ready. Close this copy, then open omnira.exe in the new folder.',
  );
  String get updaterPermission => _text(
    'updater.updaterPermission',
    'Android needs permission to install this update. Allow installs from Omnira in Settings, then return and choose Install again.',
  );
  String get updaterInstallerFailed => _text(
    'updater.updaterInstallerFailed',
    'Could not start the installer. Check available storage and try again.',
  );
  String get updaterStorage => _text(
    'updater.updaterStorage',
    'Could not save the update. Check free space and write access, then try again.',
  );
  String get updaterExists => _text(
    'updater.updaterExists',
    'This folder already contains a copy with that name. Choose a different folder to keep both.',
  );
  String get updaterUntrusted => _text(
    'updater.updaterUntrusted',
    'Omnira couldn’t verify this update. Nothing was installed. Download the official update again.',
  );
  String get updaterCancelled => _text(
    'updater.updaterCancelled',
    'The download expired or was cancelled. Download it again to continue.',
  );
  String get updaterIncompatible => _text(
    'updater.updaterIncompatible',
    'This Android package can’t update your installed copy. Keep your app and its data, and use a newer version with the same signing identity.',
  );
  String get updaterMissingPackage => _text(
    'updater.updaterMissingPackage',
    'This release has no signed update available for this device. Check the release page.',
  );
  String get updaterBusy => _text(
    'updater.updaterBusy',
    'Another update is in progress. Close it before retrying.',
  );
  String updaterDownloadingProgress(
    String percent,
    String received,
    String total,
  ) => _text(
    'updater.updaterDownloadingProgress',
    'Downloading update… {0}% ({1} / {2})',
    [percent, received, total],
  );
  String updaterDownloadingBytes(String received) => _text(
    'updater.updaterDownloadingBytes',
    'Downloading update… {0}',
    [received],
  );
  String get updaterCachedVerified => _text(
    'updater.updaterCachedVerified',
    'Using cached download. Signature and file verified. Choose Install to continue.',
  );
  String get updaterStepAllow =>
      _text('updater.updaterStepAllow', 'Allow installs');
  String updaterDownloadingProgressSpeed(
    String percent,
    String received,
    String total,
    String speed,
  ) => _text(
    'updater.updaterDownloadingProgressSpeed',
    'Downloading update… {0}% ({1} / {2}) · {3}',
    [percent, received, total, speed],
  );
  String updaterDownloadingBytesSpeed(String received, String speed) => _text(
    'updater.updaterDownloadingBytesSpeed',
    'Downloading update… {0} · {1}',
    [received, speed],
  );
  String get updaterCancelTitle =>
      _text('updater.updaterCancelTitle', 'Cancel download?');
  String get updaterCancelPrompt => _text(
    'updater.updaterCancelPrompt',
    'Stop downloading this update? You can restart it anytime from About.',
  );
  String get updaterCancelAction =>
      _text('updater.updaterCancelAction', 'Stop download');
  String updaterBadge(String version) =>
      _text('updater.updaterBadge', 'Update {0}', [version]);
}
