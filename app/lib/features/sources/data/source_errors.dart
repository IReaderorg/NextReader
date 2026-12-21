import 'dart:async';

import '../domain/source.dart';

/// Native errors are strings and the HTTP envelope renders its code through
/// toString. Match only complete, known codes for the corresponding operation.
SourceFailure sourceAdapterFailure(SourceOperation operation, Object error) {
  if (error is SourceFailure) return error;
  final issue = switch (operation) {
    SourceOperation.install || SourceOperation.installLocal => switch (error
        .toString()) {
      'source.id_mismatch' => SourceIssue.idMismatch,
      'source.metadata_mismatch' => SourceIssue.metadataMismatch,
      _ => SourceIssue.unavailable,
    },
    SourceOperation.browse => switch (error.toString()) {
      'source.conflict' || 'catalog.stale' => SourceIssue.changed,
      'source.invalid' => SourceIssue.listUnavailable,
      'catalog.limit' => SourceIssue.catalogLimit,
      _ =>
        error is TimeoutException
            ? SourceIssue.network
            : SourceIssue.unavailable,
    },
    SourceOperation.catalog => switch (error.toString()) {
      'page.permission' || 'page.unsupported' => SourceIssue.pageUnavailable,
      'catalog.limit' || 'page.limit' => SourceIssue.catalogLimit,
      'catalog.stale' || 'page.stale' || 'refresh.stale' => SourceIssue.changed,
      'catalog.invalid' ||
      'page.invalid' ||
      'refresh.invalid' => SourceIssue.catalogInvalid,
      'refresh.storage' => SourceIssue.catalogLibrary,
      'catalog.verification' => SourceIssue.catalogVerification,
      'catalog.timeout' || 'page.network' => SourceIssue.network,
      _ => SourceIssue.unavailable,
    },
    SourceOperation.diagnostics
        when error.toString() == 'diagnostics.invalidSource' =>
      SourceIssue.invalidSource,
    SourceOperation.verify => SourceIssue.verification,
    SourceOperation.cookies when error.toString() == 'source.conflict' =>
      SourceIssue.changed,
    SourceOperation.repository => SourceIssue.repoFetch,
    SourceOperation.readSettings => SourceIssue.settingsRead,
    SourceOperation.writeSettings => SourceIssue.settingsSave,
    _ =>
      error is TimeoutException ? SourceIssue.network : SourceIssue.unavailable,
  };
  return SourceFailure(issue, operation: operation, cause: error);
}
