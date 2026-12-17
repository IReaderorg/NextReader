import '../domain/tracking.dart';
import 'decode.dart';
import 'tracker_http.dart';

final class Kitsu implements TrackerApi {
  const Kitsu(this._http);
  final TrackerHttp _http;
  static const _statuses = {
    ReadingStatus.reading: 'current',
    ReadingStatus.complete: 'completed',
    ReadingStatus.hold: 'on_hold',
    ReadingStatus.dropped: 'dropped',
    ReadingStatus.planned: 'planned',
    ReadingStatus.repeating: 'current',
  };

  Uri _url(String path, [Map<String, String>? query]) =>
      Uri.https(Tracker.kitsu.apiHost!, '/api/edge/$path', query);

  Future<List<Json>> _get(
    String path,
    String token,
    Map<String, String> query,
  ) async {
    final response = await _http.request(
      'GET',
      _url(path, query),
      token: token,
      jsonApi: true,
    );
    return rows(response['data']);
  }

  @override
  Future<Account> connect(String token) async {
    final users = await _get('users', token, {'filter[self]': 'true'});
    if (users.length != 1) throw TrackIssue.credentials;
    final user = users.single;
    return Account(
      token: token,
      name: label(object(user['attributes'])['name']),
      id: identifier(user['id']),
    );
  }

  @override
  Future<List<TrackerTitle>> search(Account account, String query) async {
    final data = await _get('manga', account.token, {
      'filter[text]': query,
      'page[limit]': '20',
    });
    return data.map((item) {
      final row = object(item['attributes']);
      return TrackerTitle(
        identifier(item['id']),
        label(row['canonicalTitle']),
        chapters: count(row['chapterCount']),
      );
    }).toList();
  }

  @override
  Future<RemoteEntry?> lookup(Account account, String id) async {
    final data = await _get('library-entries', account.token, {
      'filter[userId]': account.id,
      'filter[mangaId]': identifier(id),
    });
    if (data.isEmpty) return null;
    if (data.length != 1) throw TrackIssue.invalidResponse;
    final row = object(data.single['attributes']);
    return RemoteEntry(
      Reading(
        chapter: count(row['progress']),
        status: row['reconsuming'] == true
            ? ReadingStatus.repeating
            : _statuses.decode(row['status']),
        score: score(row['ratingTwenty'], 2),
      ),
      entryId: identifier(data.single['id']),
    );
  }

  @override
  Future<void> push(
    Account account,
    String id,
    Reading reading,
    RemoteEntry? previous,
  ) async {
    final entry = previous?.entryId;
    final url = _url(
      entry == null
          ? 'library-entries'
          : 'library-entries/${identifier(entry)}',
    );
    final data = await _http.request(
      entry == null ? 'POST' : 'PATCH',
      url,
      token: account.token,
      jsonApi: true,
      json: {
        'data': {
          'type': 'libraryEntries',
          'id': ?entry,
          'attributes': {
            'status': _statuses[reading.status],
            'progress': reading.chapter,
            'reconsuming': reading.status == ReadingStatus.repeating,
            if (reading.score case final points?) 'ratingTwenty': points * 2,
          },
          if (entry == null)
            'relationships': {
              'manga': {
                'data': {'type': 'manga', 'id': identifier(id)},
              },
              'user': {
                'data': {'type': 'users', 'id': account.id},
              },
            },
        },
      },
    );
    final savedId = identifier(object(data['data'])['id']);
    if (entry != null && entry != savedId) throw TrackIssue.rejected;
  }
}
