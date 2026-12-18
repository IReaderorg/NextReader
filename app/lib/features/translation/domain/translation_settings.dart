import '../../../shared/domain/trusted_endpoint.dart';
import 'reading_rules.dart';

final class TranslationServer {
  const TranslationServer._(
    this.endpoint,
    this.source,
    this.target,
    this.local,
  );

  final Uri endpoint;
  final String source;
  final String target;
  final bool local;

  static final _language = RegExp(r'^[a-z]{2,3}(?:-[a-z0-9]{2,8})?$');

  factory TranslationServer.parse(
    String address, {
    String source = 'auto',
    String target = 'en',
  }) {
    final (:endpoint, :local) = trustedEndpoint(address, '/translate');
    source = source.trim().toLowerCase();
    target = target.trim().toLowerCase();
    if ((source != 'auto' && !_language.hasMatch(source)) ||
        !_language.hasMatch(target) ||
        target == source) {
      throw const FormatException(
        'Choose two different language codes, such as auto and en.',
      );
    }
    return TranslationServer._(endpoint, source, target, local);
  }
}

final class TranslationSettings {
  const TranslationSettings(this.rules, this.server);
  final ReadingRules rules;
  final TranslationServer? server;
}

abstract interface class TranslationRepository {
  Future<TranslationSettings> load();
  Future<void> editRules(ReadingRules Function(ReadingRules) change);
  Future<void> setServer(TranslationServer? server);
  Future<void> reset();
}
