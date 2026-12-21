part of 'app_strings.dart';

extension BackupExtraStrings on AppStrings {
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
