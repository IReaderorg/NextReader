part of 'app_strings.dart';

extension BackupExtraStrings on AppStrings {
  String get backupCustomize => _text(
    'backupExtra.customize',
    'Customize backup options',
  );
  String get backupCustomizeHint => _text(
    'backupExtra.customizeHint',
    'Choose what to include in a separate .nrb file.',
  );
  String get backupRequiredData => _text(
    'backupExtra.requiredData',
    'Always includes books, chapter text and images, source links, bookmarks, favorites, reading history and progress.',
  );
  String get backupOptionalData => _text(
    'backupExtra.optionalData',
    'Optional data for this file',
  );
  String get backupOptionCategories => _text(
    'backupExtra.optionCategories',
    'Categories, membership and category rules',
  );
  String get backupOptionAnnotations => _text(
    'backupExtra.optionAnnotations',
    'Highlights and notes',
  );
  String get backupOptionTranslations => _text(
    'backupExtra.optionTranslations',
    'Saved translations',
  );
  String get backupOptionReviews => _text(
    'backupExtra.optionReviews',
    'Book and chapter reviews',
  );
  String get backupOptionQuotes => _text(
    'backupExtra.optionQuotes',
    'Saved quotes',
  );
  String get backupOptionRules => _text(
    'backupExtra.optionRules',
    'Glossary, replacements and text filters',
  );
  String get backupOptionStatistics => _text(
    'backupExtra.optionStatistics',
    'Reading sessions and goals',
  );
  String get backupOptionDownloads => _text(
    'backupExtra.optionDownloads',
    'Download queue',
  );
  String get backupOptionCloud => _text(
    'backupExtra.optionCloud',
    'Cloud sync strategy',
  );
  String get backupCustomWarning => _text(
    'backupExtra.customWarning',
    'This file is unencrypted. Keep it private. These options do not change scheduled backups.',
  );
  String get backupPrivate => _text(
    'backupExtra.private',
    'Exit incognito mode to back up your library.',
  );
  String get backupUnlockedOnly => _text(
    'backupExtra.unlockedOnly',
    'Automatic backups wait while the device is locked or incognito mode is on. Enabling app lock revokes the schedule.',
  );
  String get backupNoLimit => _text(
    'backupExtra.noLimit',
    'Unlimited',
  );
  String backupTracked(int bytes) => _text(
    'backupExtra.tracked',
    'Copies tracked by this schedule · {0} MiB',
    [formatNumber((bytes / (1024 * 1024)).ceil())],
  );
  String get backupRollingHint => _text(
    'backupExtra.hint',
    'Keep saving unencrypted .nrb files to Download/NextReader Backups on this device. Android Trash may still use storage until emptied.',
  );
  String get backupRollingOption => _text(
    'backupExtra.option',
    'Keep scheduling after the count limit and move excess copies to Android Trash.',
  );
  String get backupRollingCount => _text(
    'backupExtra.count',
    'Maximum copies to keep',
  );
  String get backupRollingAgeLabel => _text(
    'backupExtra.ageLabel',
    'Maximum age in days',
  );
  String get backupRollingSizeLabel => _text(
    'backupExtra.sizeLabel',
    'Maximum active copies size (MiB)',
  );
  String get backupRollingScope => _text(
    'backupExtra.scope',
    'After verifying a new copy, only unchanged backups from this schedule can move to Trash. The newest stays. Manual backups, older schedules and other files are excluded. Android may permanently delete trashed copies later.',
  );
  String get backupRollingConsent => _text(
    'backupExtra.consent',
    'Allow moving old copies to Trash under these limits',
  );
  String backupRollingDays(int value) => _text(
    'backupExtra.days',
    'Maximum age in days · {0}',
    [formatNumber(value)],
  );
  String backupRollingSize(int value) => _text(
    'backupExtra.size',
    'Maximum total size · {0} MiB',
    [formatNumber(value)],
  );
}
