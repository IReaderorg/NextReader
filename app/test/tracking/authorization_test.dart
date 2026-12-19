import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/tracking/data/authorization.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

import 'tracking_fixture.dart';

class _DelayedGrant extends TrackingFixture {
  final response = Completer<TrackingAuthorization>();
  @override
  Future<TrackingAuthorization> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  }) => response.future;
}

void main() {
  const wait = TrackingFailure(TrackIssue.pending, 'finish');
  late TrackingFixture service;
  late TrackerAuthorization browser;
  final pages = <Uri>[];

  setUp(() {
    pages.clear();
    service = TrackingFixture();
    browser = TrackerAuthorization(
      service,
      open: (url) async {
        pages.add(url);
        return true;
      },
    );
  });

  Future<bool> start([Tracker tracker = Tracker.myAnimeList]) =>
      browser.authorize(tracker, clientId: 'public', reply: 'Return to reader');

  testWidgets('only a pending callback polls again after one second', (
    tester,
  ) async {
    service.rejection = wait;
    final result = start();
    await tester.pump();
    expect(pages.single.path, '/authorize');
    expect(service.calls, ['authorize', 'finish']);
    expect(service.client, 'public');
    await tester.pump(const Duration(milliseconds: 999));
    expect(service.calls, ['authorize', 'finish']);
    service.rejection = null;
    await tester.pump(const Duration(milliseconds: 1));
    expect(await result, isTrue);
    expect(service.calls, ['authorize', 'finish', 'finish']);
    browser.cancel();
    expect(service.calls, hasLength(3));
  });

  testWidgets(
    'cancellation wakes a pending poll and releases the callback once',
    (tester) async {
      service.rejection = wait;
      final result = start();
      await tester.pump();
      browser.cancel();
      browser.cancel();
      expect(await result, isFalse);
      await tester.pump(const Duration(seconds: 3));
      expect(service.calls, ['authorize', 'finish', 'cancel']);
    },
  );

  test('a late callback is released without opening the browser', () async {
    final delayed = _DelayedGrant();
    browser = TrackerAuthorization(
      delayed,
      open: (url) async {
        pages.add(url);
        return true;
      },
    );
    final result = start();
    browser.cancel();
    delayed.response.complete(
      const TrackingAuthorization(
        'https://list.example.org/authorize',
        'opaque',
      ),
    );
    expect(await result, isFalse);
    expect(pages, isEmpty);
    expect(delayed.calls, ['cancel']);
  });

  test(
    'a failed browser launch releases the listener and preserves the cause',
    () async {
      final interrupted = StateError('private diagnostic');
      browser = TrackerAuthorization(
        service,
        open: (_) async => throw interrupted,
      );
      await expectLater(
        start(),
        throwsA(
          isA<TrackingFailure>()
              .having((e) => e.operation, 'operation', 'browser')
              .having((e) => e.cause, 'cause', same(interrupted)),
        ),
      );
      expect(service.calls, ['authorize', 'cancel']);
    },
  );

  test(
    'a rejected callback is surfaced once with no further polling',
    () async {
      const failure = TrackingFailure(TrackIssue.credentials, 'finish');
      service.rejection = failure;
      await expectLater(start(), throwsA(same(failure)));
      expect(service.calls, ['authorize', 'finish', 'cancel']);
    },
  );

  test(
    'registration and manual approval leave the connection sheet open',
    () async {
      final info = service.row(Tracker.aniList, null);
      await browser.register(info.registration!);
      expect(await start(Tracker.aniList), isFalse);
      expect(service.calls, ['authorize']);
      expect(pages.map((url) => url.path), ['/register', '/authorize']);
    },
  );
}
