import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../shared/data/bounded_bytes.dart';
import '../domain/translation_job.dart';
import '../domain/translation_settings.dart';
import 'libre_translate.dart';

/// Dispatches translation requests to the configured engine while enforcing
/// identical non-redirecting, bounded-stream, timeout, and cancellation rules.
final class MultiTranslationProvider implements TranslationProvider {
  MultiTranslationProvider({
    this.createClient = http.Client.new,
    this.timeout = const Duration(seconds: 40),
  }) : _libre = LibreTranslate(createClient: createClient, timeout: timeout),
       _openAi = OpenAiCompatibleTranslate(
         createClient: createClient,
         timeout: timeout,
       ),
       _deepL = DeepLTranslate(createClient: createClient, timeout: timeout);

  final http.Client Function() createClient;
  final Duration timeout;
  final LibreTranslate _libre;
  final OpenAiCompatibleTranslate _openAi;
  final DeepLTranslate _deepL;

  @override
  Future<List<String>> translate({
    required TranslationServer server,
    required List<String> texts,
    required String apiKey,
    required Cancellation cancellation,
  }) => switch (server.provider) {
    TranslationProviderKind.libreTranslate => _libre.translate(
      server: server,
      texts: texts,
      apiKey: apiKey,
      cancellation: cancellation,
    ),
    TranslationProviderKind.openAiCompatible => _openAi.translate(
      server: server,
      texts: texts,
      apiKey: apiKey,
      cancellation: cancellation,
    ),
    TranslationProviderKind.deepL => _deepL.translate(
      server: server,
      texts: texts,
      apiKey: apiKey,
      cancellation: cancellation,
    ),
  };
}

/// OpenAI-compatible `/v1/chat/completions` translator (works with OpenAI,
/// DeepSeek, Gemini OpenAI endpoint, OpenRouter, Groq, Ollama, LM Studio).
final class OpenAiCompatibleTranslate implements TranslationProvider {
  OpenAiCompatibleTranslate({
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
  }) => _runBoundedPost(
    createClient: createClient,
    timeout: timeout,
    limit: _limit,
    cancellation: cancellation,
    build: (abort) {
      final from = server.source == 'auto'
          ? 'the detected source language'
          : server.source;
      final extra = server.prompt.isEmpty ? '' : ' ${server.prompt}';
      final systemPrompt =
          'Translate each string in the provided JSON array from $from into '
          '${server.target}. Return ONLY a valid JSON array of strings with '
          'exactly ${texts.length} items in the same order, with no commentary '
          'or markdown.$extra';
      final request =
          http.AbortableRequest('POST', server.endpoint, abortTrigger: abort)
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json; charset=utf-8'
            ..headers['Accept'] = 'application/json'
            ..bodyBytes = utf8.encode(
              jsonEncode({
                'model': server.model,
                'temperature': 0.2,
                'messages': [
                  {'role': 'system', 'content': systemPrompt},
                  {'role': 'user', 'content': jsonEncode(texts)},
                ],
              }),
            );
      if (apiKey.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $apiKey';
      }
      return request;
    },
    decode: (data) {
      if (data is! Map) {
        throw const TranslationFailure(TranslationIssue.badResponse);
      }
      final choices = data['choices'];
      if (choices is! List || choices.isEmpty || choices.first is! Map) {
        throw const TranslationFailure(TranslationIssue.badResponse);
      }
      final message = (choices.first as Map)['message'];
      final content = message is Map ? message['content'] : null;
      if (content is! String || content.trim().isEmpty) {
        throw const TranslationFailure(TranslationIssue.badResponse);
      }
      return _decodeParagraphList(content, texts.length);
    },
  );

  static List<String> _decodeParagraphList(String raw, int expectedCount) {
    var trimmed = raw.trim();
    if (trimmed.startsWith('```')) {
      final firstNewline = trimmed.indexOf('\n');
      final lastFence = trimmed.lastIndexOf('```');
      if (firstNewline != -1 && lastFence > firstNewline) {
        trimmed = trimmed.substring(firstNewline + 1, lastFence).trim();
      }
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is List &&
        decoded.length == expectedCount &&
        decoded.every((e) => e is String)) {
      return decoded.cast<String>();
    }
    if (decoded is Map) {
      final list = decoded['translations'] ?? decoded['items'];
      if (list is List &&
          list.length == expectedCount &&
          list.every((e) => e is String)) {
        return list.cast<String>();
      }
    }
    throw const TranslationFailure(TranslationIssue.badResponse);
  }
}

/// DeepL `/v2/translate` adapter (`api-free.deepl.com`, `api.deepl.com`, or
/// self-hosted DeepL-compatible proxy).
final class DeepLTranslate implements TranslationProvider {
  DeepLTranslate({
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
  }) => _runBoundedPost(
    createClient: createClient,
    timeout: timeout,
    limit: _limit,
    cancellation: cancellation,
    build: (abort) {
      final request =
          http.AbortableRequest('POST', server.endpoint, abortTrigger: abort)
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json; charset=utf-8'
            ..headers['Accept'] = 'application/json'
            ..bodyBytes = utf8.encode(
              jsonEncode({
                'text': texts,
                'target_lang': server.target.toUpperCase(),
                if (server.source != 'auto')
                  'source_lang': server.source.toUpperCase(),
              }),
            );
      if (apiKey.isNotEmpty) {
        request.headers['Authorization'] = 'DeepL-Auth-Key $apiKey';
      }
      return request;
    },
    decode: (data) {
      final list = data is Map ? data['translations'] : null;
      if (list is! List || list.length != texts.length) {
        throw const TranslationFailure(TranslationIssue.badResponse);
      }
      final out = <String>[];
      for (final item in list) {
        final text = item is Map ? item['text'] : null;
        if (text is! String) {
          throw const TranslationFailure(TranslationIssue.badResponse);
        }
        out.add(text);
      }
      return out;
    },
  );
}

Future<List<String>> _runBoundedPost({
  required http.Client Function() createClient,
  required Duration timeout,
  required int limit,
  required Cancellation cancellation,
  required http.BaseRequest Function(Future<void> abort) build,
  required List<String> Function(Object? json) decode,
}) async {
  cancellation.check();
  final client = createClient();
  final abort = Completer<void>();
  final cancelled = Completer<List<String>>();
  final remove = cancellation.onCancel(() {
    if (!abort.isCompleted) abort.complete();
    if (!cancelled.isCompleted) {
      cancelled.completeError(
        const TranslationFailure(TranslationIssue.cancelled),
      );
    }
  });
  try {
    final request = build(abort.future);
    return await Future.any([
      _send(client, request, limit, decode),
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

Future<List<String>> _send(
  http.Client client,
  http.BaseRequest request,
  int limit,
  List<String> Function(Object? json) decode,
) async {
  final response = await client.send(request);
  if (response.statusCode != 200 || (response.contentLength ?? 0) > limit) {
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
    maxBytes: limit,
    overflow: const TranslationFailure(TranslationIssue.tooLarge),
  );
  return decode(jsonDecode(utf8.decode(bytes)));
}
