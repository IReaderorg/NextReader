part of 'app_strings.dart';

extension BackupStrings on AppStrings {
  String get backupPreview => _text('backup.preview', 'Review backup');
  String get backupDrivePreview =>
      _text('backup.drivePreview', 'Restore Google Drive backup?');
  String get backupKeep => _text(
    'backup.keep',
    'Existing books stay unchanged. No extensions will be installed.',
  );
  String get backupNewer => _text(
    'backup.newer',
    'For matching quotes, reviews and translations, the newer version is kept.',
  );
  String get backupFolderFailed => _text(
    'backup.folderFailed',
    'Could not change the backup folder. Try a writable folder.',
  );
  String get backupSaved => _text('backup.saved', 'Backup saved.');
  String get backupPreviewChanged => _text(
    'backup.previewChanged',
    'The backup or library changed. Review the backup again before restoring it.',
  );
  String get backupPreviewLimit => _text(
    'backup.previewLimit',
    'There’s too much data to check this restore safely. Try a smaller backup.',
  );
  String get backupRestoreFailed => _text(
    'backup.restoreFailed',
    'Couldn’t restore this backup. Choose an intact IReader or NextReader backup up to 128 MiB.',
  );
  String get backupSaveFailed => _text(
    'backup.saveFailed',
    'Couldn’t save the backup. Check file access and available space.',
  );
  String get backupFolder => _text('backup.folder', 'Backup folder');
  String get backupAskFolder =>
      _text('backup.askFolder', 'Ask where to save each backup');
  String get backupContents => _text(
    'backup.contents',
    'Save your library, offline chapters, reading progress, bookmarks, categories, quotes, reviews and translations in a NextReader file.',
  );
  String get backupSaveAs => _text('backup.saveAs', 'Save backup as…');
  String get backupSelect => _text(
    'backup.select',
    'Choose an IReader backup or a NextReader .nrb file to review.',
  );
  String get backupFoldersFormats =>
      _text('backup.foldersFormats', 'Local folders & formats');
  String get backupLibraryStorage =>
      _text('backup.libraryStorage', 'Library storage');
  String get backupDatabase => _text(
    'backup.database',
    'Private app SQLite database (offline chapters, progress & annotations)',
  );
  String get backupDestination =>
      _text('backup.destination', 'Backup destination');
  String get backupFallback =>
      _text('backup.fallback', 'Browser download / private app storage');
  String get backupEpub => _text('backup.epub', 'EPUB import/export');
  String get backupMarkdown => _text('backup.markdown', 'TXT / Markdown');
  String get backupPdf => _text('backup.pdf', 'Text PDF ≤ 32 MiB');
  String get backupNrb => _text('backup.nrb', 'NextReader .nrb');
  String get backupLegacy => _text('backup.legacy', 'IReader legacy backup');
  String get backupPrivacy => _text(
    'backup.privacy',
    'Backups contain unencrypted books, reading history, quotes, reviews and translations. Keep them in a private location. Source packages and account credentials are excluded.',
  );
  String get backupDriveUnsupported => _text(
    'backup.driveUnsupported',
    'This library cannot restore NextReader files from Google Drive.',
  );
  String get backupDeleteDrive => _text('backup.deleteDrive', 'Delete backup');
  String get backupManageNow =>
      _text('backup.manageNow', 'Create or restore backup now');

  String backupAlready(int count) => _text(
    'backup.already',
    '{0} already in your library',
    [formatNumber(count)],
  );

  String backupReceipt(int added, int skipped) => _text(
    'backup.receipt',
    'Books restored: {0}. Duplicates skipped: {1}.',
    [formatNumber(added), formatNumber(skipped)],
  );

  String backupDriveReceipt(String file, int added, int skipped) => _text(
    'backup.driveReceipt',
    'Restored {0} from Google Drive. Books added: {1}. Duplicates skipped: {2}.',
    [file, formatNumber(added), formatNumber(skipped)],
  );

  String backupDriveDone(String file) =>
      _text('backup.driveDone', 'Restored {0} from Google Drive.', [file]);

  String backupDriveFailed(String file) => _text(
    'backup.driveFailed',
    'Could not restore {0} from Google Drive.',
    [file],
  );

  String backupDriveId(String id) => _text('backup.driveId', 'ID: {0}', [id]);

  String backupBooks(int count) => _plural('backup.books', count, const {
    'one': '{0} book to add',
    'other': '{0} books to add',
  });

  String backupUnavailable(int count) =>
      _plural('backup.unavailable', count, const {
        'one': '{0} chapter has no offline text.',
        'other': '{0} chapters have no offline text.',
      });

  String backupQuotes(int count) => _plural('backup.quotes', count, const {
    'one': '{0} saved quote',
    'other': '{0} saved quotes',
  });

  String backupReviews(int count) => _plural('backup.reviews', count, const {
    'one': '{0} local review',
    'other': '{0} local reviews',
  });

  String backupTranslations(int count) => _plural(
    'backup.translations',
    count,
    const {'one': '{0} saved translation', 'other': '{0} saved translations'},
  );
}
