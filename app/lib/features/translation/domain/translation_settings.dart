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
    final raw = address.trim();
    final uri = Uri.tryParse(raw);
    const invalid = FormatException(
      'Use an HTTPS server or a loopback address, without credentials or a query.',
    );
    if (raw.length > 512 ||
        RegExp(r'[\s@\\%]').hasMatch(raw) ||
        uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port <= 0 ||
        uri.port > 65535 ||
        !{'', '/', '/translate'}.contains(uri.path)) {
      throw invalid;
    }
    final local = {'127.0.0.1', 'localhost', '::1'}.contains(uri.host);
    if (uri.scheme != 'https' && !(local && uri.scheme == 'http')) {
      throw invalid;
    }
    source = source.trim().toLowerCase();
    target = target.trim().toLowerCase();
    if ((source != 'auto' && !_language.hasMatch(source)) ||
        !_language.hasMatch(target) ||
        target == source) {
      throw const FormatException(
        'Choose two different language codes, such as auto and en.',
      );
    }
    final endpoint = uri.replace(
      host: uri.host == 'localhost' && uri.scheme == 'http'
          ? '127.0.0.1'
          : uri.host,
      path: '/translate',
    );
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
