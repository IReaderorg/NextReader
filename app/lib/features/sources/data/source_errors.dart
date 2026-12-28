import 'dart:async';

import '../domain/source.dart';
import '../domain/source_video.dart';

/// Keep the general player decision and the safe provider-specific reason.
PlaybackFailure playbackAdapterFailure(Object error) {
  if (error is PlaybackFailure) return error;
  final code = error.toString();
  final reason = switch (error) {
    SourceFailure(:final issue) => issue,
    TimeoutException() => SourceIssue.timeout,
    _ => _hostIssue(code),
  };
  final issue = switch (code) {
    'video.expired' || 'video.stale' => PlaybackIssue.expired,
    'video.permission' => PlaybackIssue.permission,
    'video.unsupported' || 'video.invalid' => PlaybackIssue.unsupported,
    'video.limit' => PlaybackIssue.busy,
    _ => switch (reason) {
      SourceIssue.expired || SourceIssue.staleModule => PlaybackIssue.expired,
      SourceIssue.permissionDenied => PlaybackIssue.permission,
      SourceIssue.unsupportedFormat => PlaybackIssue.unsupported,
      _ => PlaybackIssue.unavailable,
    },
  };
  return PlaybackFailure(issue, error, sourceIssue: reason);
}

/// Native errors are strings and the HTTP envelope renders its code through
/// toString. Match only complete, known codes for the corresponding operation.
SourceFailure sourceAdapterFailure(SourceOperation operation, Object error) {
  if (error is SourceFailure) return error;
  final code = error.toString();
  final issue = switch (code) {
    'source.conflict' when operation == SourceOperation.rollback =>
      SourceIssue.staleModule,
    'source.text_chapter' when operation == SourceOperation.read =>
      SourceIssue.readChapter,
    'source.invalid' when operation == SourceOperation.access =>
      SourceIssue.accessInvalid,
    'source.selection_required'
        when operation == SourceOperation.inspect ||
            operation == SourceOperation.install ||
            operation == SourceOperation.installLocal =>
      SourceIssue.selectionRequired,
    _ when error is TimeoutException => SourceIssue.timeout,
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
  'source.cancelled' ||
  'source.canceled' ||
  'catalog.cancelled' ||
  'media.cancelled' => SourceIssue.cancelled,
  'source.timeout' || 'catalog.timeout' => SourceIssue.timeout,
  'source.limit' || 'media.limit' => SourceIssue.limit,
  'source.disabled' || 'source.not_found' => SourceIssue.disabled,
  'source.network' => SourceIssue.network,
  'source.authentication' => SourceIssue.authentication,
  'source.verification' => SourceIssue.verificationRequired,
  'source.rate_limited' => SourceIssue.rateLimited,
  'source.removed' => SourceIssue.removed,
  'source.unavailable' ||
  'catalog.unavailable' => SourceIssue.contentUnavailable,
  'source.subscription' => SourceIssue.subscription,
  'source.region' => SourceIssue.region,
  'source.stale' ||
  'source.outdated' ||
  'source.selection_required' => SourceIssue.staleModule,
  'source.invalid_response' ||
  'media.invalid' ||
  'video.invalid' => SourceIssue.invalidResponse,
  'source.expired' || 'media.expired' => SourceIssue.expired,
  'source.unsupported' || 'media.unsupported' => SourceIssue.unsupportedFormat,
  'source.permission' || 'media.permission' => SourceIssue.permissionDenied,
  'source.conflict' => SourceIssue.changed,
  'source.incompatible' || 'source.capabilities' => SourceIssue.incompatible,
  'source.rollback_unavailable' => SourceIssue.rollbackUnavailable,
  'source.rollback_invalid' => SourceIssue.rollbackInvalid,
  'source.dependency_conflict' => SourceIssue.dependencyConflict,
  _ => null,
};

SourceIssue _operationIssue(SourceOperation operation, String code) =>
    switch (operation) {
      SourceOperation.install || SourceOperation.installLocal => switch (code) {
        'source.id_mismatch' => SourceIssue.idMismatch,
        'source.metadata_mismatch' => SourceIssue.metadataMismatch,
        _ => SourceIssue.unavailable,
      },
      SourceOperation.discovery || SourceOperation.browse => switch (code) {
        'catalog.stale' => SourceIssue.changed,
        'source.invalid' when operation == SourceOperation.discovery =>
          SourceIssue.catalogInvalid,
        'source.invalid' => SourceIssue.listUnavailable,
        'catalog.limit' => SourceIssue.catalogLimit,
        _ => SourceIssue.unavailable,
      },
      SourceOperation.catalog => switch (code) {
        'page.permission' || 'page.unsupported' => SourceIssue.pageUnavailable,
        'catalog.limit' || 'page.limit' => SourceIssue.catalogLimit,
        'catalog.stale' ||
        'page.stale' ||
        'refresh.stale' => SourceIssue.changed,
        'source.invalid' ||
        'catalog.invalid' ||
        'page.invalid' ||
        'refresh.invalid' => SourceIssue.catalogInvalid,
        'refresh.storage' || 'catalog.storage' => SourceIssue.catalogLibrary,
        'catalog.verification' => SourceIssue.catalogVerification,
        'page.network' => SourceIssue.network,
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
