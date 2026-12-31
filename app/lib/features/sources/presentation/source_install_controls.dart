import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart';
import 'package:omnira/design/motion.dart' show LoadingBar, LoadingSpinner;

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import 'shared.dart' show SourceIssueLabel, sourceRoleLabel;
import 'source_list_filters.dart' show sourceTypesLabel;

enum SourceRowAction { enable, disable, remove }

/// Both lists act on the installation the user saw. A refresh can replace
/// that installation under the same public ID while a dialog is open.
Future<void> changeInstalledSource(
  BuildContext context,
  InstalledSource item,
  SourceRowAction action, {
  required SourceRegistry registry,
  required bool Function() active,
}) async {
  bool current() {
    if (!context.mounted || !active()) return false;
    if (identical(registry.find(item.source.id), item)) return true;
    notify(context, context.l10n.sourceRecoveryUnavailable);
    return false;
  }

  if (!current()) return;
  final removing = action == SourceRowAction.remove;
  if (removing) {
    final s = context.l10n;
    final accepted = await confirmReaderAction(
      context,
      s.sourceHubRemoveTitle(item.source.name),
      s.sourceHubRemoveDetail,
    );
    if (!accepted || !current()) return;
  }
  try {
    await registry.load();
    if (!current()) return;
    if (removing) {
      await registry.remove(item.source.id);
    } else {
      await registry.enable(item.source.id, action == SourceRowAction.enable);
    }
  } catch (error) {
    if (!context.mounted || !active()) return;
    final s = context.l10n;
    notify(
      context,
      SourceFailure.reason(error) == SourceIssue.dependencyConflict
          ? s.sourceRecoveryDependencyConflict
          : removing
          ? s.sourceHubRemoveFailed
          : s.sourceHubChangeFailed,
    );
  }
}

class SourceInstallProgress extends StatelessWidget {
  const SourceInstallProgress(this.label, {super.key, this.page = false});

  final String label;
  final bool page;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    label: label,
    excludeSemantics: true,
    child: Padding(
      padding: const EdgeInsets.all(Space.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (page) ...[
            const LoadingSpinner.page(),
            const SizedBox(height: Space.sm),
          ],
          Text(
            label,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          if (!page) ...[const SizedBox(height: Space.xs), const LoadingBar()],
        ],
      ),
    ),
  );
}

class SourceInstallError extends StatelessWidget {
  const SourceInstallError(this.message, {super.key, this.retry, this.action});

  final String message;
  final VoidCallback? retry;
  final String? action;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Material(
        color: colors.errorContainer,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .32,
          ),
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.all(Space.sm),
            child: Wrap(
              spacing: Space.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(message, style: TextStyle(color: colors.onErrorContainer)),
                if (retry != null)
                  TextButton(
                    onPressed: retry,
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onErrorContainer,
                    ),
                    child: Text(action ?? context.l10n.tryAgain),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Only known engine codes may affect installation feedback. Provider errors can
/// contain paths, credentials or URLs, so never retain them in widget state.
enum SourceInstallIssue {
  mismatch,
  package,
  local,
  reload,
  changed,
  locked,
  incompatible,
  permission,
  network,
  timeout,
  limit,
  cancelled,
  selectionRequired,
  dependencyConflict,
  rateLimited,
  invalidResponse,
  releaseExpired,
  releaseSignature,
  releaseIntegrity,
  releaseIncompatible,
  releaseUnavailable,
  releaseLimit,
  releaseInvalid,
  repositoryBusy,
  unsupported;

  static SourceInstallIssue from(Object error, {bool localFile = false}) {
    return switch (SourceFailure.reason(error)) {
      SourceIssue.idMismatch || SourceIssue.metadataMismatch => mismatch,
      SourceIssue.changed ||
      SourceIssue.disabled ||
      SourceIssue.staleModule => changed,
      SourceIssue.incompatible => incompatible,
      SourceIssue.permissionDenied => permission,
      SourceIssue.network => network,
      SourceIssue.timeout => timeout,
      SourceIssue.limit => limit,
      SourceIssue.cancelled => cancelled,
      SourceIssue.selectionRequired => selectionRequired,
      SourceIssue.dependencyConflict => dependencyConflict,
      SourceIssue.rateLimited => rateLimited,
      SourceIssue.invalidResponse => invalidResponse,
      SourceIssue.releaseExpired => releaseExpired,
      SourceIssue.releaseSignature => releaseSignature,
      SourceIssue.releaseIntegrity => releaseIntegrity,
      SourceIssue.releaseIncompatible => releaseIncompatible,
      SourceIssue.releaseUnavailable => releaseUnavailable,
      SourceIssue.releaseLimit => releaseLimit,
      SourceIssue.releaseInvalid => releaseInvalid,
      SourceIssue.repoBusy => repositoryBusy,
      SourceIssue.unsupportedFormat => unsupported,
      SourceIssue.locked => locked,
      _ => localFile ? local : package,
    };
  }

  String label(AppStrings s) => switch (this) {
    mismatch => s.sourceInstallMismatch,
    package => s.sourceInstallFailed,
    local => s.sourceInstallLocalFailed,
    reload => s.sourceInstallReloadFailed,
    changed => s.sourceRecoveryUnavailable,
    locked => s.sourceInstallLocked,
    incompatible => SourceIssue.incompatible.label(s),
    permission => SourceIssue.permissionDenied.label(s),
    network => SourceIssue.network.label(s),
    timeout => SourceIssue.timeout.label(s),
    limit => SourceIssue.limit.label(s),
    cancelled => SourceIssue.cancelled.label(s),
    selectionRequired => SourceIssue.selectionRequired.label(s),
    dependencyConflict => s.sourceRecoveryInstallConflict,
    rateLimited => SourceIssue.rateLimited.label(s),
    invalidResponse => SourceIssue.invalidResponse.label(s),
    releaseExpired => s.repoReleaseExpired,
    releaseSignature => s.repoReleaseSignature,
    releaseIntegrity => s.repoReleaseIntegrity,
    releaseIncompatible => s.repoReleaseIncompatible,
    releaseUnavailable => s.repoReleaseUnavailable,
    releaseLimit => s.repoReleaseLimit,
    releaseInvalid => s.repoReleaseInvalid,
    repositoryBusy => s.safeRepoBusy,
    unsupported => SourceIssue.unsupportedFormat.label(s),
  };
}

Future<bool> confirmSourceRollback(
  BuildContext context,
  InstalledSource current,
  InstalledSource previous,
) {
  final s = context.l10n;
  return confirmReaderAction(
    context,
    s.sourceRollback,
    [
      s.sourceRollbackReview,
      '',
      _rollbackDetails(s, previous, current.enabled),
    ].join('\n'),
    action: s.restore,
  );
}

String _rollbackDetails(AppStrings s, InstalledSource item, bool enabled) {
  final source = item.source;
  final repo = item.repository;
  return [
    s.sourceInstallSummary(source.name, source.language, source.version),
    ?sourceRoleLabel(s, source),
    ?sourceTypesLabel(s, source.supportedTypes),
    s.sourceReportId(source.id),
    s.sourceReportStatus(enabled ? s.enabled : s.disabled),
    [s.rating, source.adult ? s.sourceHubAdult : s.general].join(' · '),
    s.sourceReportRepository(
      repo == null
          ? s.sourceReportLocal
          : repo.scheme == 'https' && repo.host.isNotEmpty
          ? repo.origin
          : s.sourceReportOmitted,
    ),
    for (final origin in source.effectiveOrigins)
      s.sourceReportApproved(origin),
    for (final origin in source.coverOrigins) s.sourceReportCover(origin),
    s.sourceReportFingerprint(source.sha256),
  ].join('\n');
}

Future<bool> confirmSourceRollbackSet(
  BuildContext context,
  SourceRegistry registry,
  SourceRecoverySet review, {
  required bool Function() current,
}) async {
  final members = review.members;
  final detaching = members.any((member) => member.previous == null);
  return await sheet<bool>(
        context,
        StreamBuilder<void>(
          stream: registry.changes,
          builder: (dialog, _) {
            final s = dialog.l10n;
            final theme = Theme.of(dialog);
            // Rebuild on lock and privacy changes even when this particular
            // source is unrestricted. A companion package can be restricted.
            SecurityScope.maybeOf(dialog);
            ReadingScope.maybeOf(dialog);
            if (!current()) {
              return ListTile(
                title: Text(s.sourceRecoveryUnavailable),
                trailing: TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(s.close),
                ),
              );
            }
            return ListView.builder(
              padding: Space.sheet,
              itemCount: members.length + 2,
              itemBuilder: (_, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        s.sourceRecoverySetTitle,
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: Space.sm),
                      Text(s.sourceRecoverySetHint),
                      if (detaching) ...[
                        const SizedBox(height: Space.sm),
                        Text(
                          s.sourceRecoveryDetachWarning,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                    ],
                  );
                }
                if (index > members.length) {
                  return Padding(
                    padding: const EdgeInsets.only(top: Space.lg),
                    child: OverflowBar(
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialog, false),
                          child: Text(s.cancel),
                        ),
                        FilledButton(
                          onPressed: () {
                            if (ModalRoute.of(dialog)?.isCurrent == true) {
                              Navigator.pop(dialog, current());
                            }
                          },
                          child: Text(s.restore),
                        ),
                      ],
                    ),
                  );
                }
                final member = members[index - 1];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Divider(height: Space.section),
                    Text(
                      s.sourceRecoveryCurrent,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      _rollbackDetails(
                        s,
                        member.current,
                        member.current.enabled,
                      ),
                    ),
                    const SizedBox(height: Space.sm),
                    if (member.previous case final previous?) ...[
                      Text(
                        s.sourceRecoveryPrevious,
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(_rollbackDetails(s, previous, previous.enabled)),
                    ] else
                      Text(
                        s.sourceRecoveryDetach,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ) ??
      false;
}

String _approvalDetails(AppStrings s, WasmRepoEntry entry) => [
  s.sourceReportId(entry.id),
  s.sourceReportVersion(entry.version),
  s.sourceReportLanguage(entry.language),
  ?sourceTypesLabel(s, entry.supportedTypes),
  s.sourceRecoveryAbi(entry.abi),
  for (final origin in entry.origins) s.sourceReportApproved(origin),
  for (final origin in entry.coverOrigins) s.sourceReportCover(origin),
  s.sourceReportFingerprint(entry.sha256),
].join('\n');

Future<bool> confirmSourceInstall(
  BuildContext context,
  WasmRepoEntry entry, {
  String? title,
  SourceRegistry? registry,
  Object? backend,
  bool canInstall = true,
  Future<void> Function()? settings,
}) {
  if (!canInstall || !entry.installable) return Future.value(false);
  if (entry.release != null) return Future.value(true);
  if (entry.dependencyPlan.isNotEmpty) return Future.value(false);
  final s = context.l10n;
  return confirmReaderAction(
    context,
    title ?? s.sourceInstallConfirm(entry.name),
    _approvalDetails(s, entry),
    action: s.sourceRecoveryApprove,
  );
}

Future<bool> confirmSourceUpdates(
  BuildContext context,
  List<WasmRepoEntry> entries,
) {
  final s = context.l10n;
  return confirmReaderAction(
    context,
    s.sourceInstallConfirmUpdates(entries.length),
    [
      for (final entry in entries)
        [entry.name, _approvalDetails(s, entry)].join('\n'),
    ].join('\n\n'),
    action: s.sourceInstallApproveUpdates,
  );
}

/// Silently installs or updates every extractor-only provider in [index] so
/// video sources from this repository immediately have all extractors ready.
Future<int> syncRepositoryExtractors({
  required WasmSourceBackend backend,
  required SourceRegistry registry,
  required WasmRepoIndex index,
  required Uri repository,
  required bool Function() active,
}) async {
  final repoDeps = collectRepositoryDependencyIds(index.sources);
  var installed = 0;
  for (final candidate in index.current) {
    if (!active()) break;
    if (candidate.cachedOnly || !candidate.installable) continue;
    if (!registry.allows(candidate.requiresAdultAccess)) continue;
    final existing = registry.find(candidate.id);
    final isProvider = isProviderOnlyEntry(
      candidate,
      installedExtractorOnly: existing?.source.extractorOnly ?? false,
      dependencyIds: repoDeps,
    );
    if (!isProvider) continue;
    final alreadyCurrent =
        existing != null &&
        existing.repository == repository &&
        existing.source.version >= candidate.version &&
        (candidate.sha256.isEmpty ||
            existing.source.sha256 == candidate.sha256);
    if (alreadyCurrent) continue;
    try {
      await backend.installFromRepo(
        candidate,
        approvedOrigins: candidate.origins,
        coverOrigins: candidate.coverOrigins,
        repository: repository,
      );
      installed++;
    } catch (_) {
      // Best-effort: an individual extractor failure never blocks the repo.
    }
  }
  if (installed > 0 && active()) {
    try {
      await registry.load();
    } catch (_) {}
  }
  return installed;
}
