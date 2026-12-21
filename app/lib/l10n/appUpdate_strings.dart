part of 'app_strings.dart';

extension AppUpdateStrings on AppStrings {
  String get appUpdateHint => _text(
    'appUpdate.hint',
    'Check the latest stable NextReader release on GitHub.',
  );
  String get appUpdateConsent => _text(
    'appUpdate.consent',
    'Contact GitHub once to check the latest public NextReader release? Your version is compared locally. No files will be installed.',
  );
  String get appUpdateUnknownBuild => _text(
    'appUpdate.unknownBuild',
    'This build has no comparable version number. Check the releases page manually.',
  );
  String get appUpdateMissing => _text(
    'appUpdate.missing',
    'No public stable release was found.',
  );
  String get appUpdateLimited => _text(
    'appUpdate.limited',
    'GitHub restricted this request. Try again later.',
  );
  String get appUpdateOffline => _text(
    'appUpdate.offline',
    'Could not reach the update service. Check your connection or read the built-in changelog offline.',
  );
  String get appUpdateInvalid => _text(
    'appUpdate.invalid',
    'The release information could not be read. Check the releases page manually.',
  );
  String appUpdateAvailable(String version) => _text(
    'appUpdate.available',
    'NextReader {0} is available',
    [version],
  );
  String get appUpdateCurrent => _text(
    'appUpdate.current',
    'No newer stable release',
  );
  String appUpdateVersions(String installed, String latest) => _text(
    'appUpdate.versions',
    'Installed {0} · Latest stable {1}',
    [installed, latest],
  );
  String get appUpdateNoNotes => _text(
    'appUpdate.noNotes',
    'No release notes were published.',
  );
}
