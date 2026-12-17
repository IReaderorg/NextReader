import '../domain/tracking.dart';
import 'decode.dart';
import 'tracker_http.dart';

final class AniList implements TrackerApi {
  const AniList(this._http);
  final TrackerHttp _http;
  static const _statuses = {
    ReadingStatus.reading: 'CURRENT',
    ReadingStatus.complete: 'COMPLETED',
    ReadingStatus.hold: 'PAUSED',
    ReadingStatus.dropped: 'DROPPED',
    ReadingStatus.planned: 'PLANNING',
    ReadingStatus.repeating: 'REPEATING',
  };

  Future<Json> _query(
    String token,
    String query, [
    Json variables = const {},
  ]) async {
    final result = await _http.request(
      'POST',
      Uri.https(Tracker.aniList.apiHost!, '/'),
      token: token,
      json: {'query': query, 'variables': variables},
    );
    if (result['errors'] != null) throw TrackIssue.rejected;
    return object(result['data']);
  }

  @override
  Future<Account> connect(String token) async {
    final data = await _query(token, 'query { Viewer { id name } }');
    final user = object(data['Viewer']);
    return Account(
      token: token,
      name: label(user['name']),
      id: identifier(user['id']),
    );
  }

  @override
  Future<List<TrackerTitle>> search(Account account, String query) async {
    final data = await _query(
      account.token,
      r'query($search:String!){Page(perPage:20){media(search:$search,type:MANGA){id chapters title{userPreferred romaji native}}}}',
      {'search': query},
    );
    return rows(object(data['Page'])['media']).map((row) {
      final names = object(row['title']);
      return TrackerTitle(
        identifier(row['id']),
        label(names['userPreferred'] ?? names['romaji'] ?? names['native']),
        chapters: count(row['chapters']),
      );
    }).toList();
  }

  @override
  Future<RemoteEntry?> lookup(Account account, String id) async {
    final data = await _query(
      account.token,
      r'query($id:Int!){Media(id:$id,type:MANGA){mediaListEntry{status progress score(format:POINT_100)}}}',
      {'id': numeric(id)},
    );
    final entry = object(data['Media'])['mediaListEntry'];
    if (entry == null) return null;
    final row = object(entry);
    return RemoteEntry(
      Reading(
        chapter: count(row['progress']),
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
    final data = await _query(
      account.token,
      r'mutation($mediaId:Int!,$status:MediaListStatus!,$progress:Int!,$score:Int){SaveMediaListEntry(mediaId:$mediaId,status:$status,progress:$progress,scoreRaw:$score){id}}',
      {
        'mediaId': numeric(id),
        'status': _statuses[reading.status],
        'progress': reading.chapter,
        if (reading.score case final points?) 'score': points * 10,
      },
    );
    identifier(object(data['SaveMediaListEntry'])['id']);
  }
}
