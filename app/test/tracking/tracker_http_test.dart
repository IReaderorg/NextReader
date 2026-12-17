import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/tracking/data/tracker_http.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

void main() {
  test('rejects redirects and keeps tokens and error bodies private', () async {
    var requests = 0;
    final wire = TrackerHttp(
      createClient: () => MockClient((request) async {
        requests++;
        expect(request.url.toString(), 'https://graphql.anilist.co/');
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer fixture');
        return http.Response(
          'secret failure from service',
          307,
          headers: {'location': 'https://example.invalid/'},
        );
      }),
    );
    await expectLater(
      wire.request(
        'POST',
        Uri.https('graphql.anilist.co', '/'),
        token: 'fixture',
        json: {'query': 'query{Viewer{id}}'},
      ),
      throwsA(TrackIssue.unavailable),
    );
    expect(requests, 1);
  });
  test('rejects unapproved hosts, mixed origins and credentials in headers before opening a socket', () async {
    final api = TrackerHttp(
      createClient: () => throw StateError('No request allowed'),
    );
    for (final url in [
      'http://graphql.anilist.co/',
      'https://graphql.anilist.co.example.invalid/',
      'https://graphql.anilist.co:8443/',
      'https://example@graphql.anilist.co/',
    ]) {
      await expectLater(
        api.request('GET', Uri.parse(url), token: 'fixture'),
        throwsA(TrackIssue.rejected),
      );
    }
    await expectLater(
      api.request(
        'GET',
        Uri.https('example.invalid'),
        token: 'fixture',
        trustedOrigin: Uri.https('trusted.example'),
      ),
      throwsA(TrackIssue.rejected),
    );
    await expectLater(
      api.request(
        'GET',
        Uri.https('graphql.anilist.co'),
        token: 'line\r\ninvalid',
      ),
      throwsA(TrackIssue.credentials),
    );
    for (final server in [
      'http://reader.invalid',
      'https://reader.invalid/api',
      'https://user@reader.invalid/',
      'https://reader.invalid/?token=x',
      'https://reader.invalid/#fragment',
      'https://reader.invalid:8443',
    ]) {
      expect(() => trustedServer(server), throwsA(TrackIssue.rejected));
    }
  });

  test('oversized and malformed responses and provider errors expose only typed failures', () async {
    for (final (status, body, failure) in [
      (200, 'x' * (512 * 1024 + 1), TrackIssue.invalidResponse),
      (200, 'private diagnostic', TrackIssue.invalidResponse),
      (401, 'private diagnostic', TrackIssue.credentials),
      (429, 'private diagnostic', TrackIssue.busy),
      (503, 'private diagnostic', TrackIssue.unavailable),
    ]) {
      final api = TrackerHttp(
        createClient: () =>
            MockClient((_) async => http.Response(body, status)),
      );
      await expectLater(
        api.request('GET', Uri.https('kitsu.app'), token: 'fixture'),
        throwsA(failure),
      );
    }
  });
}
