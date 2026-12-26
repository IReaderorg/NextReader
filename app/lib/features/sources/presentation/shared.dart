import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/source.dart';

export 'package:nextreader/design/controls.dart' show notify;

extension SourceIssueLabel on SourceIssue {
  /// A retry must be able to succeed without changing the source or its grants.
  bool get canRetry => switch (this) {
    SourceIssue.unavailable ||
    SourceIssue.network ||
    SourceIssue.timeout ||
    SourceIssue.contentUnavailable ||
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

String sourceMessage(AppStrings labels, Object? error) {
  if (error is SourceFailure && error.issue == SourceIssue.cancelled &&
      error.operation == SourceOperation.verify) {
    return labels.safeVerifyCancelled;
  }
  return SourceFailure.reason(error).label(labels);
}

String sourceSubtitle(Source source) => [
  source.base.host,
  source.language,
  'v${source.versionLabel}',
  if (source.adult) '18+',
].join(' · ');

/// Only negotiated roles are labeled. Legacy installations stay unchanged.
String? sourceRoleLabel(AppStrings s, Source source) {
  if (source.extractorOnly) return s.sourceRoleExtractorOnly;
  if (source.metadataOnly) return s.sourceRoleMetadataOnly;
  if (source.extractor) return s.sourceRoleWithExtractor;
  return null;
}

/// A page may outlive the authorization that populated it. Check again when
/// privacy changes, including while a second route covers this one.
Widget sourceAccess(SourceRegistry registry, bool adult, WidgetBuilder build) {
  if (!adult) return Builder(builder: build);
  return StreamBuilder<void>(
    stream: registry.changes,
    builder: (context, _) =>
        registry.allows(adult) ? build(context) : const ClosedSource(),
  );
}

class ClosedSource extends StatelessWidget {
  const ClosedSource({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.l10n.adultContentLock)),
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SourceMessage(
            context.l10n.requireAuthenticationForAdultSources,
            icon: Icons.lock_outline,
          ),
          const AdultAccessButton(),
        ],
      ),
    ),
  );
}

class SourceMessage extends StatelessWidget {
  const SourceMessage(
    this.text, {
    super.key,
    this.retry,
    this.action,
    this.icon = Icons.cloud_off_outlined,
  });
  final String text;
  final VoidCallback? retry;
  final Widget? action;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      vertical: Space.section,
      horizontal: Space.page,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 36, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: Space.md),
        Text(text, textAlign: TextAlign.center),
        if (action case final button?) button,
        if (retry != null)
          TextButton(onPressed: retry, child: Text(context.l10n.tryAgain)),
      ],
    ),
  );
}

class SourceBody extends StatelessWidget {
  const SourceBody({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: child,
      ),
    ),
  );
}
