import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/bridge/http/http_api.dart' show RpcFailure;
import 'package:omnira/bridge/wire.dart' as wire;
import 'package:omnira/features/sources/data/wasm_backend_native.dart';
import 'package:omnira/features/sources/domain/source_video.dart';

import 'fixtures.dart';

wire.VideoResolutionReview _review(String id, String digit, {String? origin}) =>
    wire.VideoResolutionReview(
      sourceId: id,
      origins: [origin ?? 'https://$id.example.org'],
      token: digit * 64,
    );

wire.VideoQualityPage _page({bool more = false}) => wire.VideoQualityPage(
  choices: [
    wire.VideoQuality(
      id: (more ? 'd' : 'e') * 128,
      label: 'HD',
      host: 'video.example.org',
      subtitles: const [],
      subtitleDownloads: Uint32List(0),
      audioOnly: false,
      deferred_: false,
      adaptive: false,
      seekable: true,
      live: false,
      replay: false,
      castAllowed: false,
      downloadAllowed: false,
    ),
  ],
  hasNextPage: more,
);

final _first = _review('relay', 'a');
final _next = _review('player', 'b');
final _permission = isA<PlaybackFailure>().having(
  (error) => error.issue,
  'issue',
  PlaybackIssue.permission,
);

final class _Lookup {
  _Lookup(this.plans);

  final backend = NativeWasmBackend();
  final List<FutureOr<wire.VideoResolutionReview?>> plans;
  final reviews = <String>[];
  final requests = <(String?, int)>[];
  final operations = <String>[];
  final cancelled = <String>[];
  int inspections = 0;

  Stream<List<PlaybackEdition>> options({
    required Future<wire.VideoQualityPage> Function(String? token, int page)
    fetch,
    Future<bool> Function(String id, List<String> origins)? approve,
  }) => backend.videoOptionPages(
    testSource.id,
    directory: () async => 'fixture',
    plan: (dir) async => plans[inspections++],
    approve: (id, origins) async {
      reviews.add(id);
      return approve == null || await approve(id, origins);
    },
    load: (dir, page, token, id) {
      operations.add(id);
      requests.add((token, page));
      return fetch(token, page);
    },
    cancel: (dir, id) async => cancelled.add(id),
  );
}

void main() {
  test(
    'each extractor has its own review and only the terminal token pages',
    () async {
      final lookup = _Lookup([_first, _next]);
      final batches = await lookup
          .options(
            approve: (id, origins) async {
              expect(origins, ['https://$id.example.org']);
              expect(() => origins.clear(), throwsUnsupportedError);
              if (id == _next.sourceId) {
                expect(lookup.requests, [(_first.token, 0)]);
              }
              return true;
            },
            fetch: (token, page) async {
              if (token == _first.token) {
                throw const RpcFailure('video.permission');
              }
              expect(lookup.reviews, [_first.sourceId, _next.sourceId]);
              return _page(more: page == 0);
            },
          )
          .toList();
      expect(lookup.inspections, 2);
      expect(lookup.requests, [
        (_first.token, 0),
        (_next.token, 0),
        (_next.token, 1),
      ]);
      expect(lookup.operations.toSet(), hasLength(3));
      expect(batches.map((batch) => batch.single.lookup), [
        (token: _next.token, page: 0),
        (token: _next.token, page: 1),
      ]);
      expect(lookup.cancelled, isEmpty);
    },
  );

  test('a declined handoff cannot spend the previous approval', () async {
    for (final decision in [_first.sourceId, _next.sourceId]) {
      final lookup = _Lookup([_first, _next]);
      final stream = lookup.options(
        approve: (id, _) async => id != decision,
        fetch: (_, _) async => throw 'video.permission',
      );
      await expectLater(stream, emitsDone);
      final second = decision == _next.sourceId;
      expect(lookup.reviews, [_first.sourceId, if (second) _next.sourceId]);
      expect(lookup.requests, [if (second) (_first.token, 0)]);
    }
  });

  test(
    'denial without a distinct extractor and token remains permission',
    () async {
      for (final replacement in [
        null,
        _first,
        _review('player', 'a'),
        _review('relay', 'b', origin: 'https://moved.example.org'),
        _review(testSource.id, 'b'),
        _review('player', ''),
        _review('player', 'b', origin: ''),
      ]) {
        final lookup = _Lookup([_first, replacement]);
        final stream = lookup.options(
          fetch: (_, _) async => throw 'video.permission',
        );
        await expectLater(
          stream,
          emitsInOrder([emitsError(_permission), emitsDone]),
        );
        expect(lookup.inspections, 2);
        expect(lookup.reviews, [_first.sourceId]);
        expect(lookup.requests, [(_first.token, 0)]);
      }
    },
  );

  test('only reviewed page zero can lead to a new plan', () async {
    for (final (plan, error, issue) in [
      (null, 'video.permission', PlaybackIssue.permission),
      (_first, 'source.permission', PlaybackIssue.permission),
      (_first, 'video.stale', PlaybackIssue.expired),
      (_first, 'video.expired', PlaybackIssue.expired),
      (_first, 'source.cancelled', PlaybackIssue.unavailable),
      (_first, 'video.permission.extra', PlaybackIssue.unavailable),
    ]) {
      final lookup = _Lookup([plan, _next]);
      final stream = lookup.options(fetch: (_, _) async => throw error);
      await expectLater(
        stream,
        emitsError(
          isA<PlaybackFailure>().having(
            (failure) => failure.issue,
            'issue',
            issue,
          ),
        ),
      );
      expect(lookup.inspections, 1);
      expect(lookup.requests, [(plan?.token, 0)]);
      expect(lookup.reviews, [if (plan != null) plan.sourceId]);
    }
    final lookup = _Lookup([_first, _next]);
    final stream = lookup.options(
      fetch: (_, page) async {
        if (page == 0) return _page(more: true);
        throw 'video.permission';
      },
    );
    await expectLater(
      stream,
      emitsInOrder([
        isA<List<PlaybackEdition>>().having(
          (batch) => batch.single.lookup,
          'first page',
          (token: _first.token, page: 0),
        ),
        emitsError(_permission),
        emitsDone,
      ]),
    );
    expect(lookup.inspections, 1);
    expect(lookup.requests, [(_first.token, 0), (_first.token, 1)]);
  });

  test('revisited extractors and a review past the chain limit never reach the network', () async {
    // Mirrors omnira_source_host::dependencies::MAX_EXTRACTORS.
    const max = 8;
    const digits = 'cdef123456789';
    for (final (plans, count) in [
      ([_first, _next, _review('relay', 'c')], 2),
      ([_first, _next, _review('new', 'a')], 2),
      (
        [
          _first,
          _next,
          for (var n = 0; n < max - 1; n++) _review('hop$n', digits[n]),
        ],
        max,
      ),
    ]) {
      final lookup = _Lookup(plans);
      await expectLater(
        lookup.options(fetch: (_, _) async => throw 'video.permission'),
        emitsError(_permission),
      );
      expect(lookup.inspections, count == max ? max : 3);
      expect(lookup.reviews, plans.take(count).map((item) => item.sourceId));
      expect(lookup.requests, plans.take(count).map((item) => (item.token, 0)));
    }
  });

  test(
    'cancellation and access changes fence a pending second approval',
    () async {
      for (final revoke in [false, true]) {
        final lookup = _Lookup([_first, _next]);
        final decision = Completer<bool>();
        final subscription = lookup
            .options(
              approve: (id, _) async =>
                  id == _first.sourceId || await decision.future,
              fetch: (_, _) async => throw 'video.permission',
            )
            .listen((_) => fail('retired review delivered a page'));
        await Future<void>.delayed(Duration.zero);
        expect(lookup.reviews, [_first.sourceId, _next.sourceId]);
        if (revoke) {
          await lookup.backend.revokeWebsiteAccess();
        } else {
          await subscription.cancel();
        }
        decision.complete(true);
        await Future<void>.delayed(Duration.zero);
        await subscription.cancel();
        expect(lookup.requests, [(_first.token, 0)]);
        expect(lookup.cancelled, isEmpty);
      }
    },
  );

  test('closing during a new plan cannot open a later prompt', () async {
    final plan = Completer<wire.VideoResolutionReview?>();
    final lookup = _Lookup([_first, plan.future]);
    final subscription = lookup
        .options(fetch: (_, _) async => throw 'video.permission')
        .listen((_) => fail('cancelled lookup delivered a page'));
    await Future<void>.delayed(Duration.zero);
    expect(lookup.inspections, 2);
    await subscription.cancel();
    plan.complete(_next);
    await Future<void>.delayed(Duration.zero);
    expect(lookup.reviews, [_first.sourceId]);
    expect(lookup.requests, [(_first.token, 0)]);
    expect(lookup.cancelled, isEmpty);
  });

  test('an offline lookup never inherits a reviewed token', () async {
    final lookup = _Lookup([null]);
    final batches = await lookup
        .options(fetch: (_, index) async => _page(more: index == 0))
        .toList();
    expect(batches, hasLength(2));
    expect(batches.map((batch) => batch.single.lookup), [null, null]);
    expect(lookup.requests, [(null, 0), (null, 1)]);
    expect(lookup.reviews, isEmpty);
  });

  test('dropping the first batch prevents a further page request', () async {
    final lookup = _Lookup([_first, _next]);
    final batch = await lookup
        .options(
          fetch: (token, page) async {
            if (token == _first.token) throw 'video.permission';
            return _page(more: page == 0);
          },
        )
        .first;
    expect(batch.single.lookup, (token: _next.token, page: 0));
    expect(lookup.requests, [(_first.token, 0), (_next.token, 0)]);
    expect(lookup.cancelled, isEmpty);
  });

  test('only an in-flight extractor receives its own cancellation', () async {
    final lookup = _Lookup([_first, _next]);
    final result = Completer<wire.VideoQualityPage>();
    final subscription = lookup
        .options(
          fetch: (token, _) async {
            if (token == _first.token) throw 'video.permission';
            return result.future;
          },
        )
        .listen((_) => fail('cancelled lookup delivered a page'));
    await Future<void>.delayed(Duration.zero);
    expect(lookup.operations.toSet(), hasLength(2));
    await subscription.cancel();
    expect(lookup.cancelled, [lookup.operations.last]);
    result.complete(_page(more: true));
    await Future<void>.delayed(Duration.zero);
    expect(lookup.requests, [(_first.token, 0), (_next.token, 0)]);
  });
}
