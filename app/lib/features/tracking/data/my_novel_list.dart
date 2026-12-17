import '../domain/tracking.dart';
import 'decode.dart';
import 'tracker_http.dart';

/// Only a user-confirmed HTTPS origin is supported. There is no default server.
final class MyNovelList implements TrackerApi {
  MyNovelList(Uri origin, this._http)
    : _origin = trustedServer(origin.toString());
  final TrackerHttp _http;
  final Uri _origin;
  static const _statuses = {
    ReadingStatus.reading: 'reading',
    ReadingStatus.complete: 'completed',
    ReadingStatus.hold: 'on_hold',
    ReadingStatus.dropped: 'dropped',
    ReadingStatus.planned: 'planning',
  };

  Future<Json> _get(
    String token,
    String path, {
    Map<String, String>? query,
    bool allowMissing = false,
  }) => _http.request(
    'GET',
    _origin.replace(path: '/api/v1/novels$path', queryParameters: query),
    trustedOrigin: _origin,
    token: token,
    allowMissing: allowMissing,
  );

  List<Json> _novels(Json data) => rows(object(data['data'] ?? data)['novels']);

  @override
  Future<Account> connect(String token) async {
    _novels(await _get(token, '', query: {'per_page': '1'}));
    return Account(
      token: token,
      name: _origin.host,
      id: 'session',
      origin: _origin,
    );
  }

  @override
  Future<List<TrackerTitle>> search(Account account, String query) async {
    final data = await _get(
      account.token,
      '/search',
      query: {'q': query, 'limit': '20'},
    );
    return _novels(data)
        .map(
          (row) => TrackerTitle(
            identifier(row['id']),
            label(row['title']),
            chapters: count(row['total_chapters']),
          ),
        )
        .toList();
  }

  @override
  Future<RemoteEntry?> lookup(Account account, String id) async {
    final data = await _get(
      account.token,
      '/${identifier(id)}',
      allowMissing: true,
    );
    if (data.isEmpty) return null;
    final item = object(data['data']);
    if (identifier(item['id']) != id) throw TrackIssue.invalidResponse;
    if (item['progress'] == null) return null;
    final row = object(item['progress']);
    return RemoteEntry(
      Reading(
        chapter: count(row['current_chapter']),
        status: _statuses.decode(row['status']),
        score: score(row['score'], 10),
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
    if (!_statuses.containsKey(reading.status)) throw TrackIssue.rejected;
    final data = await _http.request(
      previous == null ? 'POST' : 'PUT',
      _origin.replace(path: '/api/v1/novels/${identifier(id)}/progress'),
      trustedOrigin: _origin,
      token: account.token,
      json: {
        'status': _statuses[reading.status],
        'current_chapter': reading.chapter,
        if (reading.score case final points?) 'score': points * 10,
      },
    );
    if (data['success'] == false) throw TrackIssue.rejected;
  }
}
