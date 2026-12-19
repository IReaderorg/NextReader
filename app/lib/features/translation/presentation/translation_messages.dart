import '../../../l10n/app_strings.dart';
import '../domain/translation_job.dart';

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
      null => strings.savedTranslationFailed,
    };
