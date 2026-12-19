import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';

import '../../../l10n/app_strings.dart';
import '../domain/source.dart';

/// Only known engine codes may affect installation feedback. Provider errors can
/// contain paths, credentials or URLs, so never retain them in widget state.
enum SourceInstallIssue {
  mismatch,
  package,
  local,
  reload,
  changed,
  locked;

  static SourceInstallIssue from(Object error, {bool localFile = false}) {
    final code = error is SourceFailure ? error.message : error;
    return switch (code) {
      'source.id_mismatch' || 'source.metadata_mismatch' => mismatch,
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
  };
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
