part of 'app_strings.dart';

extension TuningStrings on AppStrings {
  String get tuningOllama =>
      _text('tuning.ollama', 'Ollama (local LLM)');
  String get tuningOllamaHint =>
      _text('tuning.ollamaHint', 'Use the Ollama server on your device or a trusted HTTPS endpoint. The model must already be installed on that server.');
  String get tuningContext =>
      _text('tuning.context', 'Context size (tokens)');
  String get tuningContextHint =>
      _text('tuning.contextHint', 'Sets the input budget for each request. Ollama also uses this as its context window.');
  String get tuningParagraphs =>
      _text('tuning.paragraphs', 'Paragraphs per request');
  String get tuningStyle =>
      _text('tuning.style', 'Content type');
  String get tuningTone =>
      _text('tuning.tone', 'Tone');
  String get tuningNovel =>
      _text('tuning.novel', 'Preserve novel style');
  String get tuningLiterary =>
      _text('tuning.literary', 'Literary');
  String get tuningCreative =>
      _text('tuning.creative', 'Creative');
  String get tuningDialogue =>
      _text('tuning.dialogue', 'Dialogue');
  String get tuningNeutral =>
      _text('tuning.neutral', 'Neutral');
  String get tuningFormal =>
      _text('tuning.formal', 'Formal');
  String get tuningCasual =>
      _text('tuning.casual', 'Casual');
  String get tuningHumorous =>
      _text('tuning.humorous', 'Humorous');
  String get tuningCustom =>
      _text('tuning.custom', 'Custom');
  String tuningRange(String v0, String v1) =>
      _text('tuning.range', 'Enter a value between {0} and {1}.', [v0, v1]);
  String get tuningDelay =>
      _text('tuning.delay', 'Delay between requests');
  String tuningMs(String v0) =>
      _text('tuning.ms', '{0} ms', [v0]);
  String get tuningHideWarning =>
      _text('tuning.hideWarning', 'Hide the batch rate-limit reminder');
  String get tuningWarning =>
      _text('tuning.warning', 'Translating many chapters can use API credits or reach your provider’s rate limit.');
  String get tuningDownloadDelay =>
      _text('tuning.downloadDelay', 'Download delay');
  String get tuningDownloadHint =>
      _text('tuning.downloadHint', 'Wait between queued chapter downloads. Opening a chapter to read is not delayed.');
  String get tuningChanged =>
      _text('tuning.changed', 'This setting changed elsewhere. Reload before saving.');
  String get tuningOllamaAddress =>
      _text('tuning.ollamaAddress', 'Use HTTPS, this device, or a private IPv4 address on port 11434. In the web reader the connection starts on the host computer.');
  String get tuningOllamaHttp =>
      _text('tuning.ollamaHttp', 'This local connection uses unencrypted HTTP. Use a trusted network and confirm the server address. No API key will be sent.');
}
