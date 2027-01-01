import '../../../l10n/app_strings.dart';
import '../device_translation.dart';
import '../domain/translation_service.dart';

/// Use the same recovery advice in the foreground sheet and background list.
String translationIssueMessage(AppStrings strings, TranslationIssue? issue) =>
    switch (issue) {
      TranslationIssue.cancelled => strings.savedTranslationCancelled,
      TranslationIssue.timeout => strings.savedTranslationTimeout,
      TranslationIssue.rejected => strings.savedTranslationRejected,
      TranslationIssue.credentials => strings.savedTranslationCredentials,
      TranslationIssue.busy => strings.savedTranslationBusy,
      TranslationIssue.unavailable => strings.savedTranslationUnavailable,
      TranslationIssue.tooLarge => strings.savedTranslationTooLarge,
      TranslationIssue.badResponse => strings.savedTranslationBadResponse,
      TranslationIssue.empty => strings.savedTranslationNoText,
      TranslationIssue.stale => strings.translationStale,
      TranslationIssue.interrupted => strings.translationInterrupted,
      TranslationIssue.storage => strings.savedTranslationStorageHint,
      null => strings.savedTranslationFailed,
    };

/// Formats an optional provider HTTP status code and sanitized server error
/// message as data (never localized prose) so failed requests surface the real
/// remote reason alongside the localized recovery hint.
String? translationDiagnosticLabel({int? httpStatus, String? detail}) {
  final clean = detail?.trim();
  final hasDetail = clean != null && clean.isNotEmpty;
  if (httpStatus != null && hasDetail) {
    return 'HTTP $httpStatus · $clean';
  }
  if (httpStatus != null) return 'HTTP $httpStatus';
  return hasDetail ? clean : null;
}

extension DeviceModelMessages on DeviceModelState {
  String messageForModel(AppStrings s, {required bool nano}) => switch (this) {
    DeviceModelState.ready => nano ? s.deviceNanoReady : s.deviceReady,
    DeviceModelState.missing => nano ? s.deviceNanoMissing : s.deviceMissing,
    DeviceModelState.unsupported => s.deviceInvalidPair,
    DeviceModelState.unavailable =>
      nano ? s.deviceNanoUnavailable : s.deviceUnavailable,
    DeviceModelState.basic => s.deviceNanoBasic,
    DeviceModelState.downloading => nano ? s.deviceNanoProgress : s.mlKitBusy,
    DeviceModelState.busy => nano ? s.deviceNanoBusy : s.mlKitBusy,
  };
}
