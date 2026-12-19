import 'reading_rules.dart';

enum TranslationProviderKind { libreTranslate, openAiCompatible, deepL }

/// The engine validates and normalizes a draft before it can be loaded.
final class TranslationServer {
  const TranslationServer(
    this.endpoint, {
    this.source = 'auto',
    this.target = 'en',
    this.provider = TranslationProviderKind.libreTranslate,
    this.model = '',
    this.prompt = '',
  });

  final String endpoint;
  final String source;
  final String target;
  final TranslationProviderKind provider;
  final String model;
  final String prompt;

  String get origin => Uri.parse(endpoint).origin;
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
