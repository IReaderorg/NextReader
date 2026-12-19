part of 'app_strings.dart';

extension BackupNoticeStrings on AppStrings {
  String get backupCloudStrategy => _text(
    'backupNotice.cloudStrategy',
    'Only your sync conflict preference will be restored. Accounts and pending changes stay on the original device.',
  );

  String backupUnmatchedHistory(int count) =>
      _plural('backupNotice.unmatchedHistory', count, const {
        'one': '{0} history entry has no matching chapter.',
        'other': '{0} history entries have no matching chapter.',
      });

  String backupMissingOfflineText(int count) =>
      _plural('backupNotice.missingOfflineText', count, const {
        'one': 'The archive contains {0} chapter with no offline text.',
        'other': 'The archive contains {0} chapters with no offline text.',
      });

  String backupBooksWithoutChapters(int count) =>
      _plural('backupNotice.booksWithoutChapters', count, const {
        'one': '{0} book has no chapters.',
        'other': '{0} books have no chapters.',
      });

  String backupSkippedPages(int count) =>
      _plural('backupNotice.skippedPages', count, const {
        'one': '{0} page was skipped because its format is unsupported.',
        'other': '{0} pages were skipped because their format is unsupported.',
      });

  String backupNumericHistory(int count) =>
      _plural('backupNotice.numericHistory', count, const {
        'one': '{0} reading history entry lacks a chapter ID.',
        'other': '{0} reading history entries lack chapter IDs.',
      });

  String get backupUnsupportedFields => _text(
    'backupNotice.unsupportedFields',
    'Some fields cannot be imported. Keep the original backup.',
  );

  String backupExcludedTrackers(int count) =>
      _plural('backupNotice.excludedTrackers', count, const {
        'one': '{0} tracking entry will be skipped.',
        'other': '{0} tracking entries will be skipped.',
      });

  String backupExcludedThemes(int count) =>
      _plural('backupNotice.excludedThemes', count, const {
        'one': '{0} reader theme will be skipped.',
        'other': '{0} reader themes will be skipped.',
      });

  String backupExcludedStatistics(int count) =>
      _plural('backupNotice.excludedStatistics', count, const {
        'one': '{0} statistics record will be skipped.',
        'other': '{0} statistics records will be skipped.',
      });

  String backupExcludedSettings(int count) =>
      _plural('backupNotice.excludedSettings', count, const {
        'one': '{0} setting will be skipped.',
        'other': '{0} settings will be skipped.',
      });

  String backupPendingBooks(int count) =>
      _plural('backupNotice.pendingBooks', count, const {
        'one': '{0} book has only metadata and will stay off the shelf.',
        'other': '{0} books have only metadata and will stay off the shelf.',
      });

  String backupCollections(
    int count,
  ) => _plural('backupNotice.collections', count, const {
    'one': '{0} category in the backup. A matching name reuses your category.',
    'other':
        '{0} categories in the backup. Matching names reuse your categories.',
  });

  String backupAnnotations(int count) =>
      _plural('backupNotice.annotations', count, const {
        'one': 'The new books include {0} highlight or note.',
        'other': 'The new books include {0} highlights and notes.',
      });

  String get backupKeepGoals => _text(
    'backupNotice.keepGoals',
    'Your current reading goals will be kept.',
  );

  String get backupImportGoals => _text(
    'backupNotice.importGoals',
    'Reading goals will be imported from the backup.',
  );

  String backupReadingSessions(int count) =>
      _plural('backupNotice.readingSessions', count, const {
        'one': '{0} reading session will be merged into your statistics. Duplicates count once.',
        'other': '{0} reading sessions will be merged into your statistics. Duplicates count once.',
      });

  String backupDownloads(int count) =>
      _plural('backupNotice.downloads', count, const {
        'one': 'The backup contains {0} download job. Restored downloads start paused.',
        'other': 'The backup contains {0} download jobs. Restored downloads start paused.',
      });

  String backupReadingRules(int count) =>
      _plural('backupNotice.readingRules', count, const {
        'one': 'The backup contains {0} reading rule. Existing terms are kept.',
        'other':
            'The backup contains {0} reading rules. Existing terms are kept.',
      });

  String backupCategoryRules(int count) => _plural(
    'backupNotice.categoryRules',
    count,
    const {
      'one':
          'The backup contains {0} category rule. You decide when to apply it.',
      'other': 'The backup contains {0} category rules. You decide when to apply them.',
    },
  );
}
