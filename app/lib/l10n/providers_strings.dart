part of 'app_strings.dart';

extension ProvidersStrings on AppStrings {
  String get providersDrive =>
      _text('providers.drive', 'Google Drive');
  String get providersDriveHint =>
      _text('providers.driveHint', 'Manage backups in your private Drive app folder.');
  String get providersOpenDrive =>
      _text('providers.openDrive', 'Open Drive settings');
  String get providersPersonal =>
      _text('providers.personal', 'Personal Supabase Cloud');
  String get providersPersonalHint =>
      _text('providers.personalHint', 'Use your own database for library and reading data.');
  String get providersOpenPersonal =>
      _text('providers.openPersonal', 'Personal sync settings');
  String get providersDav =>
      _text('providers.dav', 'Custom cloud (WebDAV)');
  String get providersDavHint =>
      _text('providers.davHint', 'Use a WebDAV server such as Nextcloud or TrueNAS.');
  String get providersOpenDav =>
      _text('providers.openDav', 'Open WebDAV');
  String get providersWifi =>
      _text('providers.wifi', 'Local Wi-Fi P2P');
  String get providersOpenWifi =>
      _text('providers.openWifi', 'Open P2P console');
  String get providersStop =>
      _text('providers.stop', 'Disable automatic sync');
  String get providersStopHint =>
      _text('providers.stopHint', 'Stop automatic personal sync. Scheduled backups and other services keep their own settings.');
  String get providersStopWifi =>
      _text('providers.stopWifi', 'Also turn off local Wi-Fi transfers');
}
