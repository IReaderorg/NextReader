import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/tracking/data/tracking_store.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

void main() {
  test(
    'a concurrent change in the platform vault asks for a fresh revision',
    () async {
      final service = EngineTrackingService(
        database: 'isolated',
        prepare: (_) async => throw StateError('tracking.stale'),
      );
      await expectLater(
        service.accounts(),
        throwsA(
          isA<TrackingFailure>().having(
            (e) => e.issue,
            'issue',
            TrackIssue.stale,
          ),
        ),
      );
    },
  );

  test('private reading skips vault access even when the adapter is called directly', () async {
    var prepared = 0;
    final service = EngineTrackingService(
      database: 'isolated',
      prepare: (_) async {
        prepared++;
      },
    );
    await service.record(bookId: 7, chapter: 2, total: 10, incognito: true);
    expect(prepared, 0);
  });

  test(
    'vault errors keep the operation and cause without exposing them as text',
    () async {
      final cause = StateError('private diagnostic');
      var changed = false;
      final service = EngineTrackingService(
        database: 'isolated',
        prepare: (_) async => throw cause,
        onChanged: () => changed = true,
      );
      await expectLater(
        service.accounts(),
        throwsA(
          isA<TrackingFailure>()
              .having((e) => e.issue, 'issue', TrackIssue.storage)
              .having((e) => e.operation, 'operation', 'accounts')
              .having((e) => e.cause, 'cause', same(cause))
              .having(
                (e) => e.toString(),
                'description',
                isNot(contains('private diagnostic')),
              ),
        ),
      );
      expect(changed, isFalse);
    },
  );
}
