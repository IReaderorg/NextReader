import 'dart:isolate';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

class SpyTranslator implements TranslationProvider {
  final calls = <List<String>>[];
  Future<List<String>> Function(List<String>, Cancellation)? respond;

  @override
  Future<List<String>> translate({
    required TranslationServer server,
    required List<String> texts,
    required String apiKey,
    required Cancellation cancellation,
  }) async {
    calls.add(texts);
    return respond?.call(texts, cancellation) ??
        texts.map((t) => t.toUpperCase()).toList();
  }
}

void main() {
  final server = TranslationServer.parse('https://service.test');
  test(
    'native worker builds the approved plan without any network or credentials',
    () async {
      final settings = TranslationSettings(
        ReadingRules([
          const TextRule(
            id: '1',
            source: 'name',
            target: 'title',
            kind: RuleKind.replacement,
          ),
          const TextRule(
            id: '2',
            source: 'title',
            target: 'book',
            kind: RuleKind.glossary,
          ),
        ]),
        server,
      );
      final prepare = PrepareTranslation(
        (task) => Isolate.run(task),
        prepareText: (id, text, {required glossary}) async {
          expect(id, 11);
          expect(text, 'Name');
          return glossary ? 'book' : 'title';
        },
      );
      final plan = await prepare(settings, 11, 'Name', useGlossary: true);
      final provider = SpyTranslator();
      expect(await plan.run(provider), 'BOOK');
      final disabled = await prepare(settings, 11, 'Name', useGlossary: false);
      expect(await disabled.run(provider), 'TITLE');
    },
  );

  test('a preparation error prevents batching and provider access', () async {
    final settings = TranslationSettings(ReadingRules(const []), server);
    final prepare = PrepareTranslation(
      (task) => fail('No batches should run'),
      prepareText: (id, text, {required glossary}) async =>
          throw const RuleFailure(RuleIssue.expansion),
    );
    await expectLater(
      prepare(settings, 11, 'Name', useGlossary: true),
      throwsA(
        isA<TranslationFailure>().having(
          (error) => error.issue,
          'issue',
          TranslationIssue.tooLarge,
        ),
      ),
    );
  });

  test(
    'splits bounded batches at readable boundaries and preserves paragraphs',
    () async {
      const raw = '  hello   world\r\n\r\n  abcd🌕xy   \ncloud  ';
      final provider = SpyTranslator();
      final job = TranslationJob(raw, server, maxChars: 5, maxItems: 2);
      expect(provider.calls, isEmpty);
      final ticks = <int>[];
      final result = await job.run(
        provider,
        onProgress: (done, total) => ticks.add(done),
      );
      expect(result, raw.toUpperCase());
      expect(provider.calls.length, greaterThan(2));
      for (final call in provider.calls) {
        expect(call.join().length, lessThanOrEqualTo(5));
        expect(call.length, lessThanOrEqualTo(2));
        for (final part in call) {
          expect(part.runes.contains(0xfffd), isFalse);
          expect(part.codeUnitAt(0), isNot(inInclusiveRange(0xdc00, 0xdfff)));
          expect(
            part.codeUnitAt(part.length - 1),
            isNot(inInclusiveRange(0xd800, 0xdbff)),
          );
        }
      }
      expect(ticks.last, provider.calls.length);
    },
  );

  test('retries only the failed batch, by explicit request', () async {
    final provider = SpyTranslator();
    final job = TranslationJob('one\ntwo\nthree', server, maxItems: 1);
    provider.respond = (texts, _) async {
      if (texts.single == 'two') {
        throw const TranslationFailure(TranslationIssue.unavailable);
      }
      return ['ONE'];
    };
    await expectLater(job.run(provider), throwsA(isA<TranslationFailure>()));
    expect(provider.calls, [
      ['one'],
      ['two'],
    ]);
    provider.respond = null;
    expect(await job.run(provider), 'ONE\nTWO\nTHREE');
    expect(provider.calls, [
      ['one'],
      ['two'],
      ['two'],
      ['three'],
    ]);
  });

  test('cancel stops an in-flight provider and does not continue or expose partial content', () async {
    final provider = SpyTranslator();
    final job = TranslationJob('one\ntwo', server, maxItems: 1);
    final response = Completer<List<String>>();
    var aborted = false;
    provider.respond = (texts, cancellation) {
      cancellation.onCancel(() => aborted = true);
      return response.future;
    };
    final result = job.run(provider);
    job.cancel();
    response.complete(['ONE']);
    final cancelled = throwsA(
      isA<TranslationFailure>().having(
        (e) => e.issue,
        'issue',
        TranslationIssue.cancelled,
      ),
    );
    await expectLater(result, cancelled);
    expect(aborted, isTrue);
    await expectLater(job.run(provider), cancelled);
    expect(provider.calls.length, 1);
  });

  test(
    'rejects empty, oversized or malformed translations before publishing',
    () async {
      expect(
        () => TranslationJob('\n  ', server),
        throwsA(isA<TranslationFailure>()),
      );
      expect(
        () => TranslationJob('x' * 500001, server),
        throwsA(isA<TranslationFailure>()),
      );
      final provider = SpyTranslator()..respond = (_, _) async => [];
      final job = TranslationJob('A paragraph', server);
      await expectLater(job.run(provider), throwsA(isA<TranslationFailure>()));
      provider.respond = (_, _) async => ['x' * 2000001];
      await expectLater(job.run(provider), throwsA(isA<TranslationFailure>()));
      provider.respond = null;
      expect(await job.run(provider), 'A PARAGRAPH');
    },
  );
}
