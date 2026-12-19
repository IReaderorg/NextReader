import '../../../bridge/wire.dart' as wire;
import '../domain/speech_server.dart';

wire.SpeechServer encodeSpeechServer(SpeechServer value) => wire.SpeechServer(
  kind: wire.SpeechProvider.values.byName(value.kind.name),
  address: value.address,
  speaker: value.speaker,
  language: value.language,
  model: value.model,
  speed: value.speed,
  apiName: value.apiName,
  parameters: value.parameters,
  outputIndex: value.outputIndex,
  legacy: value.legacy,
);

SpeechServer decodeSpeechServer(wire.SpeechServer value) => SpeechServer(
  kind: ServerKind.values.byName(value.kind.name),
  address: value.address,
  speaker: value.speaker,
  language: value.language,
  model: value.model,
  speed: value.speed,
  apiName: value.apiName,
  parameters: value.parameters,
  outputIndex: value.outputIndex,
  legacy: value.legacy,
);

Future<T> speechCall<T>(String operation, Future<T> Function() action) async {
  try {
    return await action();
  } on SynthesisFailure {
    rethrow;
  } catch (error, stack) {
    final message = error.toString();
    const prefix = 'speech.';
    final issue = message.startsWith(prefix)
        ? SpeechIssue.values.asNameMap()[message.substring(prefix.length)]
        : null;
    Error.throwWithStackTrace(
      SynthesisFailure(operation, error, issue ?? SpeechIssue.unavailable),
      stack,
    );
  }
}
