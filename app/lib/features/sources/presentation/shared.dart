import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/source.dart';

export 'package:nextreader/design/controls.dart' show notify;

extension SourceIssueLabel on SourceIssue {
  String label(AppStrings s) => switch (this) {
    SourceIssue.unavailable => s.safeSourceFailed,
    SourceIssue.invalidSource => s.safeInvalidSource,
    SourceIssue.network => s.downloadNetwork,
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
    SourceIssue.cancelled => s.safeVerifyCancelled,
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
    SourceIssue.originReplacement => s.safeSourceOriginReplacement,
    SourceIssue.catalogLimit => s.sourceCatalogLimit,
    SourceIssue.catalogInvalid => s.sourceCatalogInvalid,
    SourceIssue.catalogVerification => s.sourceCatalogVerification,
    SourceIssue.catalogLibrary => s.shelfLoadFailed,
    SourceIssue.pageUnavailable => s.bookWebUnavailable,
  };
}

String sourceMessage(AppStrings labels, Object? error) =>
    SourceFailure.reason(error).label(labels);

String sourceSubtitle(Source source) => [
  source.base.host,
  source.language,
  'v${source.versionLabel}',
  if (source.adult) '18+',
].join(' · ');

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
    this.icon = Icons.cloud_off_outlined,
  });
  final String text;
  final VoidCallback? retry;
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
