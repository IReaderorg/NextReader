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
  String get backupChecking => _text('backup.checking', 'Checking backup…');
  String get backupApplying => _text('backup.applying', 'Restoring library…');
  String get backupRestoreStorage => _text(
    'backup.restoreStorage',
    'Couldn’t store the backup. Check file access and free space, then try again.',
  );
  String get backupPreviewLimit => _text(
    'backup.previewLimit',
    'This backup exceeds a file or content safety limit. IReader and LNReader files can be up to 2 GiB. Omnira files can be up to 128 MiB.',
  );
  String get backupRestoreFailed => _text(
    'backup.restoreFailed',
    'Couldn’t restore this backup. Choose an intact Omnira, IReader, or LNReader backup.',
  );
  String get backupWriteUnconfirmed => _text(
    'backup.writeUnconfirmed',
    'Couldn’t confirm the backup. Check the destination before trying again.',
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
    'Save your library, offline chapters, reading progress, bookmarks, categories, quotes, reviews and translations in an Omnira file.',
  );
  String get backupSaveAs => _text('backup.saveAs', 'Save backup as…');
  String get backupSelect => _text(
    'backup.select',
    'Choose an Omnira (.nrb), IReader, or LNReader backup to review.',
  );
  String get backupImportApps =>
      _text('backup.importApps', 'Import from other apps');
  String get backupImportIReader =>
      _text('backup.importIReader', 'Import IReader backup');
  String get backupImportIReaderHint => _text(
    'backup.importIReaderHint',
    'Choose an IReader backup (.gz, .zip, .pb, or .json) to review before importing.',
  );
  String get backupImportLnReader =>
      _text('backup.importLnReader', 'Import LNReader backup');
  String get backupImportLnReaderHint => _text(
    'backup.importLnReaderHint',
    'Choose an LNReader backup (.zip) to review books, chapters, categories, and offline text.',
  );

  String get backupRecoverText =>
      _text('backup.recoverText', 'Recover missing text');
  String get backupRecoverHint => _text(
    'backup.recoverHint',
    'Choose an Omnira (.nrb), IReader (ZIP, Protobuf, or JSON), or LNReader (.zip) backup. Recover only missing text in books already in your library.',
  );
  String get backupRecoverTitle =>
      _text('backup.recoverTitle', 'Recover chapter text?');
  String backupRecoverDetail(int chapters, int books) => _text(
    'backup.recoverDetail',
    'Empty chapters · {0}\nMatching books · {1}\n\n'
        'Books moved to another source are skipped. '
        'Existing text, notes, bookmarks and reading progress stay intact. '
        'No chapters, links, sources or downloads will be added. '
        'On Android, approval stops scheduled backups.',
    [formatNumber(chapters), formatNumber(books)],
  );
  String get backupRecoverConfirm => _text('backup.recoverConfirm', 'Recover');
  String get backupRecoverEmpty => _text(
    'backup.recoverEmpty',
    'No empty chapters matched. Choose a backup with offline text for the same books and editions.',
  );
  String get backupRecoverChanged => _text(
    'backup.recoverChanged',
    'The backup or library changed. Review the matching chapters again.',
  );
  String get backupRecoverLimit => _text(
    'backup.recoverLimit',
    'There’s too much data to check safely. Choose a smaller backup.',
  );
  String get backupRecoverFailed => _text(
    'backup.recoverFailed',
    'Couldn’t recover text. Choose a readable backup with offline chapters and use a matching app and server version.',
  );
  String backupRecoverDone(int chapters, int books) => _text(
    'backup.recoverDone',
    'Chapters recovered · {0}\nBooks updated · {1}',
    [formatNumber(chapters), formatNumber(books)],
  );

  String get backupIllustrated =>
      _text('backup.illustrated', 'Recover illustrated chapters');
  String get backupIllustratedHint => _text(
    'backup.illustratedHint',
    'Choose a local Omnira backup (.nrb). Only completely empty chapters qualify. '
        'This can’t repair missing images in existing content.',
  );
  String get backupIllustratedQuestion => _text(
    'backup.illustratedQuestion',
    'Recover these illustrated chapters?',
  );
  String backupIllustratedCounts(int chapters, int books) => _text(
    'backup.illustratedCounts',
    'Illustrated chapters · {0}\nMatching books · {1}',
    [formatNumber(chapters), formatNumber(books)],
  );
  String backupIllustratedDetail(int chapters, int books) => _text(
    'backup.illustratedDetail',
    '{0}\n\nRecover all illustrations and any accompanying text. '
        'Only empty, unavailable chapters with a unique match for both the original book and chapter links qualify. '
        'Existing content, notes, bookmarks and reading progress stay intact. '
        'On Android, approval stops scheduled backups.',
    [backupIllustratedCounts(chapters, books)],
  );
  String get backupIllustratedExact =>
      _text('backup.illustratedExact', 'Exact illustrated chapter count');
  String backupIllustratedChapters(int count) => _text(
    'backup.illustratedChapters',
    'Recoverable illustrated chapters · {0}',
    [formatNumber(count)],
  );
  String get backupIllustratedConfirm =>
      _text('backup.illustratedConfirm', 'Recover chapters');
  String get backupIllustratedEmpty => _text(
    'backup.illustratedEmpty',
    'No empty chapters matched. Choose an Omnira backup (.nrb) with illustrated chapters for the same books from their original source.',
  );
  String get backupIllustratedFailed => _text(
    'backup.illustratedFailed',
    'Couldn’t recover illustrated chapters. Choose a readable local Omnira backup (.nrb) up to 128 MiB.',
  );
  String get backupIllustratedUpgrade => _text(
    'backup.illustratedUpgrade',
    'Update the Omnira server to recover illustrated chapters. Your library hasn’t changed.',
  );
  String backupIllustratedDone(int chapters, int books) => _text(
    'backup.illustratedDone',
    'Illustrated chapters recovered · {0}\nBooks updated · {1}',
    [formatNumber(chapters), formatNumber(books)],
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
  String get backupPdf => _text('backup.pdf', 'PDF ≤ 32 MiB');
  String get backupNrb => _text('backup.nrb', 'Omnira .nrb');
  String get backupLegacy => _text('backup.legacy', 'IReader legacy backup');
  String get backupLnReader => _text('backup.lnReader', 'LNReader .zip');
  String get backupPrivacy => _text(
    'backup.privacy',
    'Backups contain unencrypted books, reading history, quotes, reviews and translations. Keep them in a private location. Source packages and account credentials are excluded.',
  );
  String get backupDriveUnsupported => _text(
    'backup.driveUnsupported',
    'This library cannot restore Omnira files from Google Drive.',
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
