import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/tracking/data/authorization.dart';
import 'package:nextreader/features/tracking/data/tracker_http.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

void main() {
  test(
    'AniList uses public client PIN authorization with no application secret',
    () async {
      late Uri opened;
      final auth = TrackerAuthorization(
        open: (url) async {
          opened = url;
          return true;
        },
      );
      expect(await auth.authorize(Tracker.aniList, '1234'), isNull);
      expect(opened.host, 'anilist.co');
      expect(opened.path, '/api/v2/oauth/authorize');
      expect(opened.queryParameters['response_type'], 'token');
      expect(opened.queryParameters['client_id'], '1234');
      expect(opened.queryParameters, isNot(contains('client_secret')));
      await expectLater(
        auth.authorize(Tracker.aniList, '123&x'),
        throwsA(TrackIssue.rejected),
      );
    },
  );

  test('MyAnimeList validates the full callback and exchanges the one-use PKCE verifier', () async {
    final requests = <http.Request>[];
    final wire = TrackerHttp(
      createClient: () => MockClient((request) async {
        requests.add(request);
        return http.Response('{"access_token":"fixture-token"}', 200);
      }),
    );
    final grant = MalGrant.create('client-id');
    final login = grant.url.queryParameters;
    final callback = Uri.parse(login['redirect_uri']!);
    expect(callback.host, '127.0.0.1');
    expect(login['state']!.length, greaterThanOrEqualTo(43));
    expect(login['code_challenge']!.length, inInclusiveRange(43, 128));
    expect(login['code_challenge_method'], 'plain');
    expect(MalGrant.create('client-id').url, isNot(grant.url));
    final correct = callback.replace(
      queryParameters: {'state': login['state']!, 'code': 'fixture-code'},
    );
    for (final bad in [
      callback,
      correct.replace(host: 'example.invalid'),
      correct.replace(path: '/different'),
      correct.replace(
        queryParameters: {'state': 'wrong', 'code': 'fixture-code'},
      ),
    ]) {
      await expectLater(
        grant.exchange(wire, bad),
        throwsA(TrackIssue.credentials),
      );
    }
    expect(requests, isEmpty);
    expect(await grant.exchange(wire, correct), 'fixture-token');
    expect(
      requests.single.url.toString(),
      'https://myanimelist.net/v1/oauth2/token',
    );
    expect(
      requests.single.bodyFields['code_verifier'],
      login['code_challenge'],
    );
    expect(requests.single.bodyFields, isNot(contains('client_secret')));
    await expectLater(
      grant.exchange(wire, correct),
      throwsA(TrackIssue.credentials),
    );
    expect(requests.length, 1);
  });

  test('cancelling a sign-in discards any late completion', () async {
    final complete = Completer<Uri>();
    final auth = TrackerAuthorization(
      open: (url) async => true,
      callback: (url, launch, stopped) async => Future.any([
        complete.future,
        stopped.then<Uri>((_) => throw TrackIssue.stale),
      ]),
    );
    final attempt = auth.authorize(Tracker.myAnimeList, 'client-id');
    auth.cancel();
    await expectLater(attempt, throwsA(TrackIssue.stale));
  });
}
