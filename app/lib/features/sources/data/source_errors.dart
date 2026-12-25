import 'dart:async';

import '../domain/source.dart';

/// Native errors are strings and the HTTP envelope renders its code through
/// toString. Match only complete, known codes for the corresponding operation.
SourceFailure sourceAdapterFailure(SourceOperation operation, Object error) {
  if (error is SourceFailure) return error;
  final code = error.toString();
  final issue = switch (code) {
    'source.conflict' when operation == SourceOperation.rollback =>
      SourceIssue.staleModule,
    'source.invalid' when operation == SourceOperation.access =>
      SourceIssue.accessInvalid,
    _ when error is TimeoutException => SourceIssue.network,
    _ => _hostIssue(code) ?? _operationIssue(operation, code),
  };
  return SourceFailure(issue, operation: operation, cause: error);
}

SourceIssue? _hostIssue(String code) => switch (code) {
  'repository.invalid' => SourceIssue.releaseInvalid,
  'repository.permission' => SourceIssue.permissionDenied,
  'repository.storage' => SourceIssue.releaseUnavailable,
  'repository.signature' => SourceIssue.releaseSignature,
  'repository.stale' => SourceIssue.releaseExpired,
  'repository.network' => SourceIssue.network,
  'repository.limit' => SourceIssue.releaseLimit,
  'repository.incompatible' => SourceIssue.releaseIncompatible,
  'repository.integrity' => SourceIssue.releaseIntegrity,
  'repository.busy' => SourceIssue.repoBusy,
  'source.network' => SourceIssue.network,
  'source.authentication' => SourceIssue.authentication,
  'source.verification' => SourceIssue.verificationRequired,
  'source.rate_limited' => SourceIssue.rateLimited,
  'source.removed' => SourceIssue.removed,
  'source.unavailable' => SourceIssue.contentUnavailable,
  'source.subscription' => SourceIssue.subscription,
  'source.region' => SourceIssue.region,
  'source.stale' => SourceIssue.staleModule,
  'source.invalid_response' => SourceIssue.invalidResponse,
  'source.expired' => SourceIssue.expired,
  'source.unsupported' => SourceIssue.unsupportedFormat,
  'source.permission' => SourceIssue.permissionDenied,
  'source.conflict' => SourceIssue.changed,
  'source.incompatible' || 'source.capabilities' => SourceIssue.incompatible,
  'source.rollback_unavailable' => SourceIssue.rollbackUnavailable,
  'source.rollback_invalid' => SourceIssue.rollbackInvalid,
  _ => null,
};

SourceIssue _operationIssue(
  SourceOperation operation,
  String code,
) => switch (operation) {
    SourceOperation.install || SourceOperation.installLocal => switch (code) {
      'source.id_mismatch' => SourceIssue.idMismatch,
      'source.metadata_mismatch' => SourceIssue.metadataMismatch,
      _ => SourceIssue.unavailable,
    },
    SourceOperation.browse => switch (code) {
      'catalog.stale' => SourceIssue.changed,
      'source.invalid' => SourceIssue.listUnavailable,
      'catalog.limit' => SourceIssue.catalogLimit,
      _ => SourceIssue.unavailable,
    },
    SourceOperation.catalog => switch (code) {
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
    SourceOperation.diagnostics when code == 'diagnostics.invalidSource' =>
      SourceIssue.invalidSource,
    SourceOperation.verify => SourceIssue.verification,
    SourceOperation.repository => SourceIssue.repoFetch,
    SourceOperation.readSettings => SourceIssue.settingsRead,
    SourceOperation.writeSettings => SourceIssue.settingsSave,
    _ => SourceIssue.unavailable,
  };
