import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:nextreader/features/translation/data/libre_translate.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

class LocalClient extends http.BaseClient {
  LocalClient(this.reply);
  final Future<http.StreamedResponse> Function(http.BaseRequest request) reply;
  final requests = <http.BaseRequest>[];
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return reply(request);
  }

  @override
  void close() => closed = true;
}

void main() {
  final server = TranslationServer.parse('https://service.test', target: 'fr');
  http.StreamedResponse json(String data, [int status = 200]) =>
      http.StreamedResponse(Stream.value(utf8.encode(data)), status);
  Matcher issue(TranslationIssue expected) => throwsA(
    isA<TranslationFailure>().having((e) => e.issue, 'issue', expected),
  );

  test(
    'sends only approved paragraphs and optional key in a non-redirecting POST',
    () async {
      final client = LocalClient((request) async {
        expect(request.url, server.endpoint);
        expect(request.followRedirects, isFalse);
        expect(request.method, 'POST');
        expect(request, isA<http.AbortableRequest>());
        expect(jsonDecode((request as http.Request).body), {
          'q': ['天', 'Sea'],
          'source': 'auto',
          'target': 'fr',
          'format': 'text',
          'api_key': 'example-token',
        });
        return json('{"translatedText":["Ciel","Mer"]}');
      });
      final provider = LibreTranslate(createClient: () => client);
      expect(client.requests, isEmpty);
      final result = await provider.translate(
        server: server,
        texts: ['天', 'Sea'],
        apiKey: 'example-token',
        cancellation: Cancellation(),
      );
      expect(result, ['Ciel', 'Mer']);
      expect(client.closed, isTrue);
      expect(client.requests.length, 1);
    },
  );

  test(
    'does not forward keys through redirects or expose a server error message',
    () async {
      for (final status in [302, 403, 429, 500]) {
        final client = LocalClient(
          (_) async => json('{"error":"private content"}', status),
        );
        final future = LibreTranslate(createClient: () => client).translate(
          server: server,
          texts: ['Secret'],
          apiKey: 'private key',
          cancellation: Cancellation(),
        );
        await expectLater(
          future,
          throwsA(
            isA<TranslationFailure>().having(
              (e) => e.toString(),
              'message',
              isNot(contains('private')),
            ),
          ),
        );
        expect(client.requests.length, 1);
        expect(client.closed, isTrue);
      }
    },
  );

  test('aborts a blocked transport on cancel or timeout', () async {
    for (final cancel in [true, false]) {
      final client = LocalClient((request) async {
        await (request as http.AbortableRequest).abortTrigger;
        throw http.RequestAbortedException(request.url);
      });
      final token = Cancellation();
      final pending =
          LibreTranslate(
            createClient: () => client,
            timeout: const Duration(milliseconds: 50),
          ).translate(
            server: server,
            texts: ['Text'],
            apiKey: '',
            cancellation: token,
          );
      if (cancel) token.cancel();
      await expectLater(
        pending,
        issue(cancel ? TranslationIssue.cancelled : TranslationIssue.timeout),
      );
      expect(client.closed, isTrue);
    }
  });

  test('limits streamed responses and rejects invalid structures', () async {
    for (final body in [
      'invalid json',
      '{"translatedText":123}',
      '{"translatedText":[]}',
      'x' * 300000,
    ]) {
      final client = LocalClient((request) async {
        expect((request as http.Request).body, isNot(contains('api_key')));
        return json(body);
      });
      await expectLater(
        LibreTranslate(createClient: () => client).translate(
          server: server,
          texts: ['Text'],
          apiKey: '',
          cancellation: Cancellation(),
        ),
        issue(
          body.length > 262144
              ? TranslationIssue.tooLarge
              : TranslationIssue.badResponse,
        ),
      );
      expect(client.closed, isTrue);
    }
  });
}
