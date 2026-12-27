import 'package:nextreader/features/tracking/domain/tracking.dart';

/// Synthetic account rows and captured operations for interaction tests.
class TrackingFixture implements TrackingService {
  static const title = TrackerTitle('11', 'Tide', chapters: 10);
  static const progress = Reading(
    chapter: 5,
    status: ReadingStatus.reading,
    score: 7,
  );
  final connected = <Tracker>{};
  final links = <Tracker, TrackingLink>{};
  final calls = <String>[];
  final lookups = <int?>[];
  int revision = 0;
  bool scores = true;
  bool rereading = true;
  bool unreadable = false;
  TrackingFailure? rejection;
  TrackerInfo? requested;
  Reading? update;
  bool? enabled;
  String? destination;
  String? server;
  String? client;
  String? username;
  String? replaceRevision;
  String? secret;
  String? code;
  String? query;

  @override
  Future<List<TrackerInfo>> accounts({int? bookId}) async {
    lookups.add(bookId);
    return [for (final tracker in Tracker.values) row(tracker, bookId)];
  }

  TrackerInfo row(Tracker tracker, int? bookId) {
    final browser =
        tracker == Tracker.aniList || tracker == Tracker.myAnimeList;
    return TrackerInfo(
      tracker: tracker,
      connected: connected.contains(tracker),
      unreadable: unreadable && tracker == Tracker.aniList,
      issue: unreadable && tracker == Tracker.aniList
          ? TrackIssue.storage
          : null,
      name: connected.contains(tracker) ? 'Reader' : '',
      count: links.containsKey(tracker) ? 1 : 0,
      revision: 'v$revision',
      host: tracker == Tracker.myNovelList ? destination : 'list.example.org',
      scores: scores,
      rereading: rereading,
      link: bookId == null ? null : links[tracker],
      registration: browser ? 'https://list.example.org/register' : null,
      redirect: browser ? 'https://list.example.org/return' : null,
    );
  }

  @override
  Future<String> origin(String address) async {
    server = address;
    return 'https://reader.example.org';
  }

  @override
  Future<void> connect(
    Tracker tracker,
    TrackingMethod method, {
    required String secret,
    String clientId = '',
    String username = '',
    String code = '',
    String? origin,
    String? replaceRevision,
  }) async {
    calls.add(method.name);
    client = clientId;
    this.username = username;
    destination = origin;
    this.replaceRevision = replaceRevision;
    this.secret = secret;
    this.code = code;
    if (rejection case final error?) throw error;
    connected.add(tracker);
    revision++;
  }

  @override
  Future<TrackingAuthorization> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  }) async {
    calls.add('authorize');
    client = clientId;
    return TrackingAuthorization(
      'https://list.example.org/authorize',
      tracker == Tracker.myAnimeList ? 'opaque' : null,
    );
  }

  @override
  Future<void> finish(String attemptId) async {
    calls.add('finish');
    if (rejection case final error?) throw error;
  }

  @override
  Future<void> cancel(String attemptId) async {
    calls.add('cancel');
  }

  @override
  Future<List<TrackerTitle>> search(TrackerInfo account, String query) async {
    calls.add('search');
    requested = account;
    this.query = query;
    return [title];
  }

  @override
  Future<void> change(
    TrackerInfo account,
    TrackingAction action, {
    int? bookId,
    TrackerTitle? title,
    bool? enabled,
    Reading? reading,
    String? reviewKey,
  }) async {
    calls.add(action.name);
    requested = account;
    if (rejection case final error?) throw error;
    revision++;
    final tracker = account.tracker;
    switch (action) {
      case TrackingAction.disconnect:
        unreadable = false;
        connected.remove(tracker);
        links.remove(tracker);
      case TrackingAction.link:
        links[tracker] = TrackingLink(title!, progress);
      case TrackingAction.unlink:
        links.remove(tracker);
      case TrackingAction.send:
        update = reading;
        links[tracker] = TrackingLink(links[tracker]!.title, reading);
      case TrackingAction.automatic:
        this.enabled = enabled;
        final link = links[tracker]!;
        links[tracker] = TrackingLink(
          link.title,
          link.last,
          automatic: enabled!,
        );
      case TrackingAction.refresh:
        break;
    }
  }

  @override
  Future<void> record({
    required int bookId,
    required int chapter,
    required int total,
    required bool incognito,
  }) async {
    calls.add('record');
  }
}

class FakeBrowser implements TrackerBrowser {
  @override
  Future<bool> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  }) async => false;
  @override
  Future<void> register(String address) async {}
  @override
  void cancel() {}
}
