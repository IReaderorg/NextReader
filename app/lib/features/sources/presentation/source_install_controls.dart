import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';

import '../../../l10n/app_strings.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import 'shared.dart' show SourceIssueLabel;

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
  rateLimited,
  invalidResponse,
  unsupported;

  static SourceInstallIssue from(Object error, {bool localFile = false}) {
    return switch (SourceFailure.reason(error)) {
      SourceIssue.idMismatch || SourceIssue.metadataMismatch => mismatch,
      SourceIssue.changed || SourceIssue.staleModule => changed,
      SourceIssue.incompatible => incompatible,
      SourceIssue.permissionDenied => permission,
      SourceIssue.network => network,
      SourceIssue.rateLimited => rateLimited,
      SourceIssue.invalidResponse => invalidResponse,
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
    rateLimited => SourceIssue.rateLimited.label(s),
    invalidResponse => SourceIssue.invalidResponse.label(s),
    unsupported => SourceIssue.unsupportedFormat.label(s),
  };
}

Future<bool> confirmSourceRollback(
  BuildContext context,
  InstalledSource current,
  InstalledSource previous,
) {
  final s = context.l10n;
  final source = previous.source;
  final repo = previous.repository;
  return confirmReaderAction(
    context,
    s.sourceRollback,
    [
      s.sourceRollbackReview,
      '',
      s.sourceInstallSummary(source.name, source.language, source.version),
      s.sourceReportId(source.id),
      s.sourceReportStatus(current.enabled ? s.enabled : s.disabled),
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
    ].join('\n'),
    action: s.restore,
  );
}

String _approvalDetails(AppStrings s, WasmRepoEntry entry) => [
  s.sourceReportId(entry.id),
  s.sourceReportVersion(entry.version),
  s.sourceReportLanguage(entry.language),
  s.sourceRecoveryAbi(entry.abi),
  for (final origin in entry.origins) s.sourceReportApproved(origin),
  for (final origin in entry.coverOrigins) s.sourceReportCover(origin),
  s.sourceReportFingerprint(entry.sha256),
].join('\n');

Future<bool> confirmSourceInstall(
  BuildContext context,
  WasmRepoEntry entry, {
  String? title,
}) {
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
