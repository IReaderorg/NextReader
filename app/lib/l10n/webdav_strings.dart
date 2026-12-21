part of 'app_strings.dart';

extension WebDavStrings on AppStrings {
  String get davTitle => _text(
    'webdav.title',
    'WebDAV backups',
  );
  String get davHelp => _text(
    'webdav.help',
    'Use a public HTTPS WebDAV address, including Nextcloud or TrueNAS. Omit credentials and query parameters. The limit is 128 MiB.',
  );
  String get davNative => _text(
    'webdav.native',
    'Use the installed app for WebDAV. The browser cannot send your password through the sync server.',
  );
  String get davUpload => _text(
    'webdav.upload',
    'Upload a new backup',
  );
  String get davPreview => _text(
    'webdav.preview',
    'Download for review',
  );
  String get davFolder => _text(
    'webdav.folder',
    'Existing WebDAV folder URL',
  );
  String get davFile => _text(
    'webdav.file',
    'Full .nrb file URL',
  );
  String get davShare => _text(
    'webdav.share',
    'Send a new unencrypted .nrb file to this address. It includes your library, offline content, covers, reading history, notes, reviews and saved translations. Anyone with file access can read it.',
  );
  String get davFetch => _text(
    'webdav.fetch',
    'Download this file to temporary storage. Review the changes before restoring. The preview expires after 10 minutes.',
  );
  String get davAuth => _text(
    'webdav.auth',
    'Your username and app password go to this server once. NextReader does not save them.',
  );
  String get davUser => _text(
    'webdav.user',
    'Username',
  );
  String get davPassword => _text(
    'webdav.password',
    'App password',
  );
  String get davInvalid => _text(
    'webdav.invalid',
    'Check the HTTPS address and credentials.',
  );
  String get davUncertain => _text(
    'webdav.uncertain',
    'Upload not confirmed. Check the remote folder before trying again.',
  );
  String get davBusy => _text(
    'webdav.busy',
    'Finish the current WebDAV transfer or preview first.',
  );
  String get davExpired => _text(
    'webdav.expired',
    'The approval expired or the library changed. Start again.',
  );
  String get davFailed => _text(
    'webdav.failed',
    'WebDAV transfer failed. Check the file, permissions and server address.',
  );
}
