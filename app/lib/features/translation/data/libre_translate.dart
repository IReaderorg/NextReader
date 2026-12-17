import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../shared/data/bounded_bytes.dart';
import '../domain/translation_job.dart';
import '../domain/translation_settings.dart';

/// A request owns its client and a single short-lived key. Never relay the
/// chapter, a credential or a server-provided error message through a redirect.
final class LibreTranslate implements TranslationProvider {
  LibreTranslate({
    this.createClient = http.Client.new,
    this.timeout = const Duration(seconds: 40),
  });
  final http.Client Function() createClient;
  final Duration timeout;
  static const _limit = 256 * 1024;

  @override
  Future<List<String>> translate({
    required TranslationServer server,
    required List<String> texts,
    required String apiKey,
    required Cancellation cancellation,
  }) async {
    cancellation.check();
    final client = createClient();
    final abort = Completer<void>();
    final cancelled = Completer<List<String>>();
    final remove = cancellation.onCancel(() {
      if (!abort.isCompleted) abort.complete();
      cancelled.completeError(
        const TranslationFailure(TranslationIssue.cancelled),
      );
    });
    try {
      final request =
          http.AbortableRequest(
              'POST',
              server.endpoint,
              abortTrigger: abort.future,
            )
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json; charset=utf-8'
            ..headers['Accept'] = 'application/json'
            ..bodyBytes = utf8.encode(
              jsonEncode({
                'q': texts,
                'source': server.source,
                'target': server.target,
                'format': 'text',
                if (apiKey.isNotEmpty) 'api_key': apiKey,
              }),
            );
      return await Future.any([
        _post(client, request, texts.length),
        cancelled.future,
      ]).timeout(timeout);
    } on TimeoutException {
      if (!abort.isCompleted) abort.complete();
      throw const TranslationFailure(TranslationIssue.timeout);
    } on TranslationFailure {
      rethrow;
    } on FormatException {
      throw const TranslationFailure(TranslationIssue.badResponse);
    } on Exception {
      cancellation.check();
      throw const TranslationFailure(TranslationIssue.unavailable);
    } finally {
      remove();
      client.close();
    }
  }

  Future<List<String>> _post(
    http.Client client,
    http.BaseRequest request,
    int count,
  ) async {
    final response = await client.send(request);
    if (response.statusCode != 200 || (response.contentLength ?? 0) > _limit) {
      await response.stream.listen(null).cancel();
      throw TranslationFailure(switch (response.statusCode) {
        200 || 413 => TranslationIssue.tooLarge,
        401 || 403 => TranslationIssue.credentials,
        429 => TranslationIssue.busy,
        400 || 422 => TranslationIssue.rejected,
        _ => TranslationIssue.unavailable,
      });
    }
    final bytes = await readBoundedBytes(
      response.stream,
      maxBytes: _limit,
      overflow: const TranslationFailure(TranslationIssue.tooLarge),
    );
    final data = jsonDecode(utf8.decode(bytes));
    final value = data is Map ? data['translatedText'] : null;
    if (count == 1 && value is String) return [value];
    if (value is! List ||
        value.length != count ||
        value.any((e) => e is! String)) {
      throw const TranslationFailure(TranslationIssue.badResponse);
    }
    return value.cast<String>();
  }
}
