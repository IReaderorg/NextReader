part of 'app_strings.dart';

extension SourceReportStrings on AppStrings {
  String get sourceReportTitle => _text('sourceReport.title', 'Source report');
  String get sourceReportRecoveryTitle =>
      _text('sourceReport.recoveryTitle', 'Source report & recovery');
  String get sourceReportRecoveryHint => _text(
    'sourceReport.recoveryHint',
    'Diagnostics, origins, SHA-256 and reinstall',
  );
  String get sourceReportHeading =>
      _text('sourceReport.heading', 'NextReader WASM Source Report');
  String sourceReportId(String id) => _text('sourceReport.id', 'ID: {0}', [id]);
  String sourceReportVersion(int version) =>
      _text('sourceReport.version', 'Version: {0}', [version]);
  String sourceReportLanguage(String language) =>
      _text('sourceReport.language', 'Language: {0}', [language]);
  String sourceReportStatus(String state) =>
      _text('sourceReport.status', 'Status: {0}', [state]);
  String sourceReportBase(String origin) =>
      _text('sourceReport.base', 'Source origin: {0}', [origin]);
  String sourceReportRepository(String origin) =>
      _text('sourceReport.repository', 'Repository: {0}', [origin]);
  String get sourceReportLocal =>
      _text('sourceReport.local', 'Local WASM file');
  String get sourceReportOmitted => _text('sourceReport.omitted', 'Omitted');
  String sourceReportApproved(String origin) =>
      _text('sourceReport.approved', 'Approved origin: {0}', [origin]);
  String sourceReportCover(String origin) =>
      _text('sourceReport.cover', 'Cover origin: {0}', [origin]);
  String sourceReportFingerprint(String hash) =>
      _text('sourceReport.fingerprint', 'SHA-256: {0}', [hash]);
  String get sourceReportPrivacy => _text(
    'sourceReport.privacy',
    'Only the report below will be copied. It excludes the source name, URL paths, credentials and settings.',
  );
  String get sourceReportMissing => _text(
    'sourceReport.missing',
    'This package has no verified SHA-256 fingerprint. Reinstall it from a trusted copy.',
  );
  String get sourceReportCopyTooltip =>
      _text('sourceReport.copyTooltip', 'Copy source report');
  String get sourceReportCopy => _text('sourceReport.copy', 'Copy report');
  String get sourceReportCopied =>
      _text('sourceReport.copied', 'Report copied.');
  String get sourceReportChanged => _text(
    'sourceReport.changed',
    'The source changed. Review the updated report before copying it.',
  );
  String get sourceReportFailed =>
      _text('sourceReport.failed', 'Could not load the report.');
  String get sourceReportSettings =>
      _text('sourceReport.settings', 'Source settings');
  String get sourceReportRecover =>
      _text('sourceReport.recover', 'Recover / reinstall');
  String get sourceReportFetching =>
      _text('sourceReport.fetching', 'Checking the repository…');
  String get sourceReportUnlisted => _text(
    'sourceReport.unlisted',
    'This source is no longer listed in the repository.',
  );
  String get sourceReportInstalled =>
      _text('sourceReport.installed', 'Installation complete.');
  String get sourceRecoveryApprove =>
      _text('sourceRecovery.approve', 'Approve & install');
  String sourceRecoveryAbi(int version) =>
      _text('sourceRecovery.abi', 'ABI {0}', [formatNumber(version)]);
  String get sourceRecoveryUnavailable => _text(
    'sourceRecovery.unavailable',
    'This package has changed or is unavailable. Reopen the source to review it.',
  );
  String get sourceRecoveryUnverified => _text(
    'sourceRecovery.unverified',
    'Could not verify the installation of this source. Check the installed sources and try again.',
  );
  String get sourceReportRecoveryFailed => _text(
    'sourceReport.recoveryFailed',
    'Could not check the repository. Try again.',
  );
}
