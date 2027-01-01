import 'reading_rules.dart';
import 'translation_service.dart' show TranslationIssue;

enum TranslationProviderKind {
  libreTranslate,
  openAiCompatible,
  deepL,
  ollama,
  openAi,
  openRouter,
  deepSeek,
  nvidia,
  claude,
  gemini,
  googleTranslate,
  huggingFace,
  mlKit,
  geminiNano;

  bool get onDevice => this == mlKit || this == geminiNano;

  bool get requiresKey => switch (this) {
    openAi || openRouter || deepSeek || nvidia || claude || gemini => true,
    _ => false,
  };

  bool get usesModel =>
      requiresKey || this == openAiCompatible || this == ollama;
  bool get fixed => requiresKey || this == googleTranslate;

  String get address => switch (this) {
    openAi => 'https://api.openai.com',
    openRouter => 'https://openrouter.ai',
    deepSeek => 'https://api.deepseek.com',
    nvidia => 'https://integrate.api.nvidia.com',
    claude => 'https://api.anthropic.com',
    gemini => 'https://generativelanguage.googleapis.com',
    googleTranslate => 'https://translate.googleapis.com',
    huggingFace => 'https://api-inference.huggingface.co',
    mlKit => 'device://mlkit',
    geminiNano => 'device://gemini-nano',
    ollama => 'http://127.0.0.1:11434',
    _ => '',
  };

  // The engine decides which endpoints are valid. Use this only to present
  // the cleartext warning and hide the credential field before approval.
  bool showLocalNetworkWarning(String endpoint) {
    if (this != ollama) return false;
    final address = Uri.tryParse(endpoint.trim());
    return address != null &&
        address.scheme == 'http' &&
        !const {'127.0.0.1', '::1', 'localhost'}.contains(address.host);
  }

  List<String> get presets => switch (this) {
    openAi => const ['gpt-3.5-turbo'],
    openRouter => const ['openrouter/auto', 'google/gemini-2.0-flash-exp:free'],
    deepSeek => const ['deepseek-chat'],
    nvidia => const ['meta/llama-3.1-8b-instruct'],
    claude => const ['claude-3-5-sonnet-20241022'],
    gemini => const ['gemini-2.0-flash'],
    ollama => const ['llama2'],
    _ => const [],
  };
}

enum TranslationStyle { general, literary, creative, dialogue }

enum TranslationTone { neutral, formal, casual, humorous }

final class TranslationTuning {
  const TranslationTuning({
    this.contextTokens = 0,
    this.paragraphs = 0,
    this.delayMs = 3000,
    this.style = TranslationStyle.general,
    this.tone = TranslationTone.neutral,
    this.preserveNovelStyle = true,
    this.hideBatchWarning = false,
  });

  final int contextTokens, paragraphs, delayMs;
  final TranslationStyle style;
  final TranslationTone tone;
  final bool preserveNovelStyle, hideBatchWarning;

  TranslationTuning withLimits({
    required int contextTokens,
    required int paragraphs,
  }) => TranslationTuning(
    contextTokens: contextTokens,
    paragraphs: paragraphs,
    delayMs: delayMs,
    style: style,
    tone: tone,
    preserveNovelStyle: preserveNovelStyle,
    hideBatchWarning: hideBatchWarning,
  );
}

/// The engine validates and normalizes a draft before it can be loaded.
final class TranslationServer {
  const TranslationServer(
    this.endpoint, {
    this.source = 'auto',
    this.target = 'en',
    this.provider = TranslationProviderKind.libreTranslate,
    this.model = '',
    this.prompt = '',
    this.tuning,
  });

  final String endpoint;
  final String source;
  final String target;
  final TranslationProviderKind provider;
  final String model;
  final String prompt;
  final TranslationTuning? tuning;

  String get origin => switch (provider) {
    TranslationProviderKind.mlKit => 'ML Kit',
    TranslationProviderKind.geminiNano => 'Gemini Nano',
    _ => Uri.parse(endpoint).origin,
  };
}

final class SavedTranslationModel {
  const SavedTranslationModel(
    this.endpoint,
    this.model, {
    this.contextTokens,
    this.paragraphs,
  });

  // Older providers have no recorded limit. An explicit zero selects Auto.
  final int? contextTokens, paragraphs;

  final String endpoint;
  final String model;
  String get origin => Uri.parse(endpoint).origin;
}

final class TranslationSettings {
  const TranslationSettings(
    this.rules,
    this.server, {
    this.savedModels = const {},
  });

  final Map<TranslationProviderKind, SavedTranslationModel> savedModels;
  final ReadingRules rules;
  final TranslationServer? server;
}

final class TranslationModel {
  const TranslationModel(this.id, this.name);

  final String id;
  final String name;
}

final class TranslationConnectionCheck {
  const TranslationConnectionCheck({
    required this.ok,
    this.statusCode,
    this.latencyMs = 0,
    this.issue,
    this.detail,
  });

  final bool ok;
  final int? statusCode;
  final int latencyMs;
  final TranslationIssue? issue;
  final String? detail;
}

abstract interface class TranslationModelCatalog {
  Future<List<TranslationModel>> models({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
  });
}

abstract interface class TranslationConnectionTester {
  Future<TranslationConnectionCheck> testConnection({
    required TranslationProviderKind provider,
    required String endpoint,
    required String apiKey,
    String? model,
  });
}

abstract interface class TranslationRepository {
  Future<TranslationSettings> load();
  Future<void> putRule(TextRule entry, {required int revision});
  Future<void> removeRule(String id, {required int revision});
  Future<void> moveRule(String id, int direction, {required int revision});
  Future<String> prepareText(int bookId, String text, {required bool glossary});
  Future<void> setServer(TranslationServer? server);
  Future<void> reset();
}
