import '../../l10n/app_strings.dart';
import 'domain/source.dart';

extension SourceIssueLabel on SourceIssue {
  /// A retry must be able to succeed without changing the source or its grants.
  bool get canRetry => switch (this) {
    SourceIssue.unavailable ||
    SourceIssue.network ||
    SourceIssue.timeout ||
    SourceIssue.contentUnavailable ||
    SourceIssue.permissionDenied ||
    SourceIssue.busy ||
    SourceIssue.verification ||
    SourceIssue.readChapter ||
    SourceIssue.catalogLibrary ||
    SourceIssue.settingsRead ||
    SourceIssue.repoBusy ||
    SourceIssue.repoFetch ||
    SourceIssue.repoRead => true,
    _ => false,
  };

  String label(AppStrings s) => switch (this) {
    SourceIssue.unavailable => s.safeSourceFailed,
    SourceIssue.invalidSource => s.safeInvalidSource,
    SourceIssue.network => s.downloadNetwork,
    SourceIssue.timeout => s.sourceTimeout,
    SourceIssue.limit => s.sourceLimit,
    SourceIssue.selectionRequired => s.sourceInstallVariant,
    SourceIssue.idMismatch => s.sourceInstallMismatch,
    SourceIssue.metadataMismatch => s.sourceInstallMismatch,
    SourceIssue.changed => s.downloadChanged,
    SourceIssue.disabled => s.downloadUnavailable,
    SourceIssue.locked => s.sourceInstallLocked,
    SourceIssue.content => s.downloadContent,
    SourceIssue.illustratedChapter => s.safeSourceIllustratedChapter,
    SourceIssue.noMatch => s.noChaptersAvailable,
    SourceIssue.busy => s.safeSourceBusy,
    SourceIssue.rating => s.safeSourceRating,
    SourceIssue.origin => s.safeSourceOrigin,
    SourceIssue.downgrade => s.safeSourceDowngrade,
    SourceIssue.invalidLink => s.safeSourceLink,
    SourceIssue.listUnavailable => s.safeSourceList,
    SourceIssue.noSelection => s.downloadInvalid,
    SourceIssue.copyLimit => s.safeSourceCopyLimit,
    SourceIssue.fileLimit => s.safeSourceFileLimit,
    SourceIssue.verification => s.safeVerifyFailed,
    SourceIssue.nativeVerification => s.safeVerifyNative,
    SourceIssue.cancelled => s.cancelled,
    SourceIssue.preview => s.safeSourcePreview,
    SourceIssue.visibility => s.sourceHubChangeFailed,
    SourceIssue.noLink => s.safeSourceNoLink,
    SourceIssue.chapterMissing => s.safeSourceMissing,
    SourceIssue.removeUnavailable => s.safeSourceRemove,
    SourceIssue.backupMissing => s.safeSourceBackupMissing,
    SourceIssue.migrationTarget => s.safeMigrationTarget,
    SourceIssue.migrationSearch => s.safeMigrationSearch,
    SourceIssue.migrationMatch => s.safeMigrationMatch,
    SourceIssue.migrationApply => s.safeMigrationApply,
    SourceIssue.migrationLoad => s.safeMigrationLoad,
    SourceIssue.readChapter => s.safeSourceReadRetry,
    SourceIssue.repoName => s.safeRepoName,
    SourceIssue.repoRead => s.safeRepoRead,
    SourceIssue.repoSave => s.safeRepoSave,
    SourceIssue.repoLimit => s.safeRepoLimit,
    SourceIssue.repoDuplicate => s.safeRepoDuplicate,
    SourceIssue.repoChanged => s.safeRepoChanged,
    SourceIssue.repoBusy => s.safeRepoBusy,
    SourceIssue.repoUnavailable => s.safeRepoUnavailable,
    SourceIssue.settingsRead => s.safeSourceSettingsRead,
    SourceIssue.settingsSave => s.safeSourceSettingsSave,
    SourceIssue.repoFetch => s.sourceInstallRepositoryFailed,
    SourceIssue.releaseInvalid => s.repoReleaseInvalid,
    SourceIssue.releaseSignature => s.repoReleaseSignature,
    SourceIssue.releaseIntegrity => s.repoReleaseIntegrity,
    SourceIssue.releaseExpired => s.repoReleaseExpired,
    SourceIssue.releaseLimit => s.repoReleaseLimit,
    SourceIssue.releaseIncompatible => s.repoReleaseIncompatible,
    SourceIssue.releaseUnavailable => s.repoReleaseUnavailable,
    SourceIssue.originReplacement => s.safeSourceOriginReplacement,
    SourceIssue.catalogLimit => s.sourceCatalogLimit,
    SourceIssue.catalogInvalid => s.sourceCatalogInvalid,
    SourceIssue.catalogVerification => s.sourceCatalogVerification,
    SourceIssue.catalogLibrary => s.shelfLoadFailed,
    SourceIssue.pageUnavailable => s.bookWebUnavailable,
    SourceIssue.authentication => s.sourceAuthentication,
    SourceIssue.verificationRequired => s.sourceVerificationRequired,
    SourceIssue.rateLimited => s.sourceRateLimited,
    SourceIssue.removed => s.sourceRemoved,
    SourceIssue.contentUnavailable => s.sourceContentUnavailable,
    SourceIssue.subscription => s.sourceSubscription,
    SourceIssue.region => s.sourceRegion,
    SourceIssue.staleModule => s.sourceStaleModule,
    SourceIssue.invalidResponse => s.sourceInvalidResponse,
    SourceIssue.expired => s.videoExpired,
    SourceIssue.unsupportedFormat => s.sourceUnsupportedFormat,
    SourceIssue.permissionDenied => s.sourcePermissionDenied,
    SourceIssue.incompatible => s.sourceIncompatible,
    SourceIssue.rollbackUnavailable => s.sourceRollbackUnavailable,
    SourceIssue.rollbackInvalid => s.sourceRollbackInvalid,
    SourceIssue.rollbackUnverified => s.sourceRecoveryUnverified,
    SourceIssue.dependencyConflict => s.sourceRecoveryDependencyConflict,
    SourceIssue.accessInvalid => s.sourceAccessInvalid,
  };
}
