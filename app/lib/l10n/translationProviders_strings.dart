part of 'app_strings.dart';

extension TranslationProvidersStrings on AppStrings {
  String get providerOpenAi => _text(
    'translationProviders.openAi',
    'OpenAI (ChatGPT)',
  );
  String get providerRouter => _text(
    'translationProviders.router',
    'OpenRouter',
  );
  String get providerDeepSeek => _text(
    'translationProviders.deepSeek',
    'DeepSeek',
  );
  String get providerNvidia => _text(
    'translationProviders.nvidia',
    'NVIDIA NIM',
  );
  String get providerClaude => _text(
    'translationProviders.claude',
    'Claude (Anthropic)',
  );
  String get providerGemini => _text(
    'translationProviders.gemini',
    'Gemini',
  );
  String get providerGoogle => _text(
    'translationProviders.google',
    'Google Translate (public)',
  );
  String get providerHelsinki => _text(
    'translationProviders.helsinki',
    'Hugging Face (Helsinki-NLP)',
  );
  String get providerGoogleHint => _text(
    'translationProviders.googleHint',
    'No key required. Google receives approved text in the HTTPS request URL, which the service may log. Large texts use multiple requests. Availability and rate limits vary.',
  );
  String get providerCloudHint => _text(
    'translationProviders.cloudHint',
    'Use your provider key when you approve translation. Presets are editable. Check model availability and pricing with the provider. Routing services may forward text to another provider.',
  );
  String get providerHelsinkiHint => _text(
    'translationProviders.helsinkiHint',
    'Enter two-letter source and target codes, such as fr and en. The server must host the corresponding Helsinki-NLP opus-mt model. Replace the legacy server address if needed.',
  );
  String get providerNativeKeys => _text(
    'translationProviders.nativeKeys',
    'Use the installed app for providers that require keys. The browser only supports requests without credentials.',
  );
}
