import '../../../shared/domain/trusted_endpoint.dart';
import 'reading_rules.dart';

enum TranslationProviderKind {
  libreTranslate,
  openAiCompatible,
  deepL;

  String get label => switch (this) {
    TranslationProviderKind.libreTranslate => 'LibreTranslate',
    TranslationProviderKind.openAiCompatible => 'OpenAI-compatible',
    TranslationProviderKind.deepL => 'DeepL',
  };

  String get defaultPath => switch (this) {
    TranslationProviderKind.libreTranslate => '/translate',
    TranslationProviderKind.openAiCompatible => '/v1/chat/completions',
    TranslationProviderKind.deepL => '/v2/translate',
  };
}

final class TranslationServer {
  const TranslationServer._(
    this.endpoint,
    this.source,
    this.target,
    this.local,
    this.provider,
    this.model,
    this.prompt,
  );

  final Uri endpoint;
  final String source;
  final String target;
  final bool local;
  final TranslationProviderKind provider;
  final String model;
  final String prompt;

  static final _language = RegExp(r'^[a-z]{2,3}(?:-[a-z0-9]{2,8})?$');

  factory TranslationServer.parse(
    String address, {
    String source = 'auto',
    String target = 'en',
    TranslationProviderKind provider = TranslationProviderKind.libreTranslate,
    String model = '',
    String prompt = '',
  }) {
    final (:endpoint, :local) = trustedEndpoint(address, provider.defaultPath);
    source = source.trim().toLowerCase();
    target = target.trim().toLowerCase();
    model = model.trim();
    prompt = prompt.trim();
    if ((source != 'auto' && !_language.hasMatch(source)) ||
        !_language.hasMatch(target) ||
        target == source) {
      throw const FormatException(
        'Choose two different language codes, such as auto and en.',
      );
    }
    if (provider == TranslationProviderKind.openAiCompatible &&
        (model.isEmpty || model.length > 128)) {
      throw const FormatException(
        'Enter a model name, such as gpt-4o-mini or deepseek-chat.',
      );
    }
    if (model.length > 128 || prompt.length > 512) {
      throw const FormatException('Model or custom instructions are too long.');
    }
    return TranslationServer._(
      endpoint,
      source,
      target,
      local,
      provider,
      model,
      prompt,
    );
  }
}

final class TranslationSettings {
  const TranslationSettings(this.rules, this.server);
  final ReadingRules rules;
  final TranslationServer? server;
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
