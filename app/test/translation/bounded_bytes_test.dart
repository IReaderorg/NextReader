import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_http.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/shared/data/bounded_bytes.dart';

void main() {
  test(
    'both consumers honor exact byte limits across streamed chunks',
    () async {
      Stream<List<int>> chunks() => Stream.fromIterable([
        [1, 2],
        [3, 4],
      ]);
      expect(await readBounded(chunks(), 4), [1, 2, 3, 4]);
      await expectLater(
        readBounded(chunks(), 3),
        throwsA(
          isA<SourceFailure>().having(
            (e) => e.message,
            'error',
            'File exceeds the size limit.',
          ),
        ),
      );
      const overflow = TranslationFailure(TranslationIssue.tooLarge);
      await expectLater(
        readBoundedBytes(chunks(), maxBytes: 3, overflow: overflow),
        throwsA(same(overflow)),
      );
    },
  );

  test('overflow cancels a subscription immediately', () async {
    var cancelled = false;
    Stream<List<int>> chunks() async* {
      try {
        yield [1];
        yield [2];
        fail('should not request more data');
      } finally {
        cancelled = true;
      }
    }

    await expectLater(readBounded(chunks(), 1), throwsA(isA<SourceFailure>()));
    expect(cancelled, isTrue);
  });
}
