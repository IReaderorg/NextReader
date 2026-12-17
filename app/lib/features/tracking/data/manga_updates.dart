import '../domain/tracking.dart';
import 'decode.dart';
import 'tracker_http.dart';

final class MangaUpdates implements TrackerApi {
  const MangaUpdates(this._http);
  final TrackerHttp _http;
  static const _statuses = {
    ReadingStatus.reading: 0,
    ReadingStatus.planned: 1,
    ReadingStatus.complete: 2,
    ReadingStatus.dropped: 3,
    ReadingStatus.hold: 4,
  };
  Uri _url(String path) =>
      Uri.https(Tracker.mangaUpdates.apiHost!, '/v1/$path');

  @override
  Future<Account> connect(String token) async {
    final data = await _http.request('GET', _url('lists'), token: token);
    if (rows(data['items']).isEmpty) throw TrackIssue.credentials;
    return Account(token: token, name: 'MangaUpdates', id: 'session');
  }

  @override
  Future<List<TrackerTitle>> search(Account account, String query) async {
    final data = await _http.request(
      'POST',
      _url('series/search'),
      json: {'search': query, 'perpage': 20},
    );
    return rows(data['results']).map((item) {
      final row = object(item['record']);
      return TrackerTitle(
        identifier(row['series_id']),
        label(row['title']),
        chapters: count(row['latest_chapter']),
      );
    }).toList();
  }

  @override
  Future<RemoteEntry?> lookup(Account account, String id) async {
    final row = await _http.request(
      'GET',
      _url('lists/series/${numeric(id)}'),
      token: account.token,
      allowMissing: true,
    );
    if (row.isEmpty) return null;
    if (numeric(object(row['series'])['id']) != numeric(id)) {
      throw TrackIssue.invalidResponse;
    }
    final state = row['status'];
    return RemoteEntry(
      Reading(
        chapter: state == null ? 0 : count(object(state)['chapter']),
        status: _statuses.decode(row['list_id']),
      ),
    );
  }

  @override
  Future<void> push(
    Account account,
    String id,
    Reading reading,
    RemoteEntry? previous,
  ) async {
    final listId = _statuses[reading.status];
    if (listId == null || reading.score != null) throw TrackIssue.rejected;
    final path = previous == null ? 'lists/series' : 'lists/series/update';
    final data = await _http.request(
      'POST',
      _url(path),
      token: account.token,
      json: [
        {
          'series': {'id': numeric(id)},
          'list_id': listId,
          'status': {'chapter': reading.chapter},
        },
      ],
    );
    if (data['status'] != 'success') throw TrackIssue.rejected;
  }
}
