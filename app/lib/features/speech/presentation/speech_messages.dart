import '../../../l10n/app_strings.dart';
import '../domain/speech_server.dart';

extension SpeechProviderLabel on ServerKind {
  String label(AppStrings labels) => switch (this) {
    ServerKind.coqui => labels.speechCoqui,
    ServerKind.gradio => labels.speechGradio,
    ServerKind.openai => labels.speechOpenai,
    ServerKind.piper => labels.speechPiper,
  };
}

extension SpeechIssueMessage on SpeechIssue {
  String profileMessage(AppStrings labels) => this == SpeechIssue.tooLarge
      ? labels.speechProfileLimit
      : message(labels);

  String message(AppStrings labels) => switch (this) {
    SpeechIssue.endpoint => labels.speechEndpoint,
    SpeechIssue.identifier => labels.speechIdentifier,
    SpeechIssue.model => labels.speechModel,
    SpeechIssue.speed => labels.speechSpeed,
    SpeechIssue.method => labels.speechMethod,
    SpeechIssue.parameters => labels.speechParameters,
    SpeechIssue.cancelled => labels.cancelled,
    SpeechIssue.rejected => labels.speechRejected,
    SpeechIssue.busy => labels.speechBusy,
    SpeechIssue.timeout => labels.speechTimeout,
    SpeechIssue.unavailable => labels.speechUnavailable,
    SpeechIssue.tooLarge => labels.speechTooLarge,
    SpeechIssue.badResponse => labels.speechBadResponse,
    SpeechIssue.storage => labels.speechStorage,
    SpeechIssue.stale => labels.speechStale,
    SpeechIssue.name => labels.speechName,
  };
}
