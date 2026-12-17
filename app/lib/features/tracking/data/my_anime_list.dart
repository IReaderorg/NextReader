import '../domain/tracking.dart';
import 'decode.dart';
import 'tracker_http.dart';

final class MyAnimeList implements TrackerApi {
  const MyAnimeList(this._http);
  final TrackerHttp _http;
  static const _statuses = {
    ReadingStatus.reading: 'reading',
    ReadingStatus.complete: 'completed',
    ReadingStatus.hold: 'on_hold',
    ReadingStatus.dropped: 'dropped',
    ReadingStatus.planned: 'plan_to_read',
    ReadingStatus.repeating: 'reading',
  };

  Uri _url(String path, [Map<String, String>? query]) =>
      Uri.https(Tracker.myAnimeList.apiHost!, '/v2/$path', query);

  @override
  Future<Account> connect(String token) async {
    final user = await _http.request('GET', _url('users/@me'), token: token);
    return Account(
      token: token,
      name: label(user['name']),
      id: identifier(user['id']),
    );
  }

  @override
  Future<List<TrackerTitle>> search(Account account, String query) async {
    final data = await _http.request(
      'GET',
      _url('manga', {'q': query, 'limit': '20', 'fields': 'num_chapters'}),
      token: account.token,
    );
    return rows(data['data']).map((item) {
      final row = object(item['node']);
      return TrackerTitle(
        identifier(row['id']),
        label(row['title']),
        chapters: count(row['num_chapters']),
      );
    }).toList();
  }

  @override
  Future<RemoteEntry?> lookup(Account account, String id) async {
    final data = await _http.request(
      'GET',
      _url('manga/${numeric(id)}', {
        'fields': 'my_list_status{status,score,num_chapters_read,is_rereading}',
      }),
      token: account.token,
    );
    if (numeric(data['id']) != numeric(id)) throw TrackIssue.invalidResponse;
    if (data['my_list_status'] == null) return null;
    final row = object(data['my_list_status']);
    return RemoteEntry(
      Reading(
        chapter: count(row['num_chapters_read']),
        status: row['is_rereading'] == true
            ? ReadingStatus.repeating
            : _statuses.decode(row['status']),
        score: score(row['score']),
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
    final data = await _http.request(
      'PATCH',
      _url('manga/${numeric(id)}/my_list_status'),
      token: account.token,
      form: {
        'status': _statuses[reading.status]!,
        'num_chapters_read': reading.chapter.toString(),
        'is_rereading': (reading.status == ReadingStatus.repeating).toString(),
        if (reading.score case final points?) 'score': points.toString(),
      },
    );
    if (data['num_chapters_read'] != reading.chapter ||
        data['status'] != _statuses[reading.status]) {
      throw TrackIssue.rejected;
    }
  }
}
