import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nextreader/features/tracking/data/anilist.dart';
import 'package:nextreader/features/tracking/data/my_anime_list.dart';
import 'package:nextreader/features/tracking/data/kitsu.dart';
import 'package:nextreader/features/tracking/data/manga_updates.dart';
import 'package:nextreader/features/tracking/data/my_novel_list.dart';
import 'package:nextreader/features/tracking/data/tracker_http.dart';
import 'package:nextreader/features/tracking/domain/tracking.dart';

TrackerHttp fixture(
  String host,
  List<Object> responses,
  List<http.Request> calls,
) => TrackerHttp(
  createClient: () => MockClient((request) async {
    calls.add(request);
    expect(request.url.host, host);
    expect(request.url.scheme, 'https');
    expect(request.followRedirects, isFalse);
    expect(request.url.toString(), isNot(contains('fixture-secret')));
    final body = responses.removeAt(0);
    if (body is http.Response) return body;
    return http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
  }),
);

const token = 'fixture-secret';
const progress = Reading(chapter: 9, status: ReadingStatus.hold, score: 7);

void main() {
  test('AniList searches by variable and updates existing media with 100-point scores', () async {
    final calls = <http.Request>[];
    final api = AniList(
      fixture('graphql.anilist.co', [
        {
          'data': {
            'Viewer': {'id': 4, 'name': 'Reader'},
          },
        },
        {
          'data': {
            'Page': {
              'media': [
                {
                  'id': 22,
                  'title': {'romaji': '雪'},
                  'chapters': 10,
                },
              ],
            },
          },
        },
        {
          'data': {
            'Media': {
              'mediaListEntry': {
                'id': 36,
                'progress': 3,
                'status': 'CURRENT',
                'score': 55,
              },
            },
          },
        },
        {
          'data': {
            'SaveMediaListEntry': {'id': 36},
          },
        },
      ], calls),
    );
    final account = await api.connect(token);
    expect(account.name, 'Reader');
    final result = (await api.search(account, '雪"\$')).single;
    expect(result.title, '雪');
    expect(result.chapters, 10);
    final entry = await api.lookup(account, result.id);
    expect(entry?.reading.chapter, 3);
    await api.push(account, result.id, progress, entry);
    final search = jsonDecode(utf8.decode(calls[1].bodyBytes)) as Json;
    expect((search['variables'] as Json)['search'], '雪"\$');
    expect(search['query'], isNot(contains('雪')));
    expect((jsonDecode(calls.last.body) as Json)['variables'], {
      'mediaId': 22,
      'progress': 9,
      'status': 'PAUSED',
      'score': 70,
    });
    for (final request in calls) {
      expect(request.headers['Authorization'], 'Bearer $token');
    }
  });
  test('MyAnimeList reads existing progress and uses the manga list PATCH contract', () async {
    final calls = <http.Request>[];
    final api = MyAnimeList(
      fixture('api.myanimelist.net', [
        {'id': 10, 'name': 'Reader'},
        {
          'data': [
            {
              'node': {'id': 31, 'title': 'Tide', 'num_chapters': 13},
            },
          ],
        },
        {
          'id': 31,
          'my_list_status': {
            'status': 'reading',
            'num_chapters_read': 5,
            'score': 6,
          },
        },
        {'status': 'on_hold', 'num_chapters_read': 9},
      ], calls),
    );
    final account = await api.connect(token);
    final result = (await api.search(account, 'Tide')).single;
    final entry = await api.lookup(account, result.id);
    expect(entry?.reading.score, 6);
    await api.push(account, result.id, progress, entry);
    expect(calls.first.url.path, '/v2/users/@me');
    expect(calls[1].url.queryParameters['q'], 'Tide');
    expect(calls.last.url.path, '/v2/manga/31/my_list_status');
    expect(calls.last.method, 'PATCH');
    expect(calls.last.bodyFields, containsPair('num_chapters_read', '9'));
    expect(calls.last.bodyFields, containsPair('score', '7'));
    expect(calls.last.bodyFields, containsPair('status', 'on_hold'));
    expect(calls.last.bodyFields, containsPair('is_rereading', 'false'));
  });
  test('Kitsu resolves the right library entry and distinguishes create and update', () async {
    final calls = <http.Request>[];
    final api = Kitsu(
      fixture('kitsu.app', [
        {
          'data': [
            {
              'id': '14',
              'attributes': {'name': 'Reader'},
            },
          ],
        },
        {
          'data': [
            {
              'id': '22',
              'attributes': {'canonicalTitle': 'Tide', 'chapterCount': 11},
            },
          ],
        },
        {'data': <Json>[]},
        {
          'data': {'id': '36'},
        },
        {
          'data': [
            {
              'id': '36',
              'attributes': {
                'progress': 9,
                'status': 'on_hold',
                'ratingTwenty': 14,
              },
            },
          ],
        },
        {
          'data': {'id': '36'},
        },
      ], calls),
    );
    final account = await api.connect(token);
    final result = (await api.search(account, 'Tide')).single;
    expect(await api.lookup(account, result.id), isNull);
    await api.push(account, result.id, progress, null);
    final entry = await api.lookup(account, result.id);
    expect(entry?.reading.score, 7);
    await api.push(account, result.id, progress, entry);
    expect(calls[2].url.queryParameters, containsPair('filter[userId]', '14'));
    expect(calls[2].url.queryParameters, containsPair('filter[mangaId]', '22'));
    expect(calls[3].method, 'POST');
    final payload = (jsonDecode(calls[3].body) as Json)['data'] as Json;
    expect(payload['relationships'], contains('manga'));
    expect(payload['attributes'], containsPair('ratingTwenty', 14));
    expect(calls.last.method, 'PATCH');
    expect(calls.last.url.path, '/api/edge/library-entries/36');
    expect(calls.last.headers['Content-Type'], 'application/vnd.api+json');
  });
  test(
    'MangaUpdates authenticates lists and sends a single bounded update array',
    () async {
      final calls = <http.Request>[];
      final api = MangaUpdates(
        fixture('api.mangaupdates.com', [
          [
            {'list_id': 0, 'type': 'read'},
          ],
          {
            'results': [
              {
                'record': {
                  'series_id': 23,
                  'title': 'Tide',
                  'latest_chapter': 7,
                },
              },
            ],
          },
          {
            'series': {'id': 23},
            'list_id': 0,
            'status': {'chapter': 5},
          },
          {'status': 'success'},
        ], calls),
      );
      final account = await api.connect(token);
      final result = (await api.search(account, 'Tide')).single;
      final entry = await api.lookup(account, result.id);
      expect(entry?.reading.status, ReadingStatus.reading);
      await api.push(
        account,
        result.id,
        const Reading(chapter: 6, status: ReadingStatus.hold),
        entry,
      );
      expect(calls[1].url.path, '/v1/series/search');
      expect(calls[1].headers['Authorization'], isNull);
      expect(calls.last.url.path, '/v1/lists/series/update');
      expect(jsonDecode(calls.last.body), [
        {
          'series': {'id': 23},
          'list_id': 4,
          'status': {'chapter': 6},
        },
      ]);
    },
  );
  test('MyNovelList keeps source identifiers intact and maps scores separately from progress', () async {
    final calls = <http.Request>[];
    final api = MyNovelList(
      Uri.https('reader.example'),
      fixture('reader.example', [
        {
          'data': {'novels': <Json>[]},
        },
        {
          'data': {
            'novels': [
              {'id': 'book-uuid', 'title': 'Tide', 'total_chapters': 10},
            ],
          },
        },
        {
          'data': {
            'id': 'book-uuid',
            'progress': {
              'status': 'reading',
              'current_chapter': 4,
              'score': 80,
            },
          },
        },
        {'success': true},
      ], calls),
    );
    final account = await api.connect(token);
    final result = (await api.search(account, 'Tide')).single;
    final entry = await api.lookup(account, result.id);
    expect(entry?.reading.score, 8);
    await api.push(account, result.id, progress, entry);
    expect(calls.last.url.path, '/api/v1/novels/book-uuid/progress');
    expect(calls.last.method, 'PUT');
    expect(jsonDecode(calls.last.body), {
      'current_chapter': 9,
      'status': 'on_hold',
      'score': 70,
    });
    await expectLater(
      api.lookup(account, '../api'),
      throwsA(TrackIssue.invalidResponse),
    );
    expect(calls.length, 4);
  });
}
