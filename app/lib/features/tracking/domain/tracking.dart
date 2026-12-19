enum TrackIssue implements Exception {
  unavailable,
  credentials,
  busy,
  rejected,
  invalidResponse,
  storage,
  stale,
  conflict,
}

bool validToken(String value) =>
    value.isNotEmpty &&
    value.length <= 8192 &&
    value.codeUnits.every((v) => v > 32 && v < 127);

enum Tracker { aniList, myAnimeList, kitsu, mangaUpdates, myNovelList }

enum ReadingStatus { reading, complete, hold, dropped, planned, repeating }

final class Account {
  const Account({
    required this.token,
    required this.name,
    required this.id,
    this.origin,
  });
  final Uri? origin;
  final String token;
  final String name;
  final String id;
}

final class TrackerTitle {
  const TrackerTitle(this.id, this.title, {this.chapters = 0});
  final String id;
  final String title;
  final int chapters;
}

final class Reading {
  const Reading({required this.chapter, required this.status, this.score});
  final int chapter;
  final ReadingStatus status;

  /// Optional 1–10 score. A null score always leaves the provider's rating alone.
  final int? score;
}

final class RemoteEntry {
  const RemoteEntry(this.reading, {this.entryId});
  final Reading reading;
  final String? entryId;
}

abstract interface class TrackerApi {
  Future<Account> connect(String token);
  Future<List<TrackerTitle>> search(Account account, String query);
  Future<RemoteEntry?> lookup(Account account, String id);
  Future<void> push(
    Account account,
    String id,
    Reading reading,
    RemoteEntry? previous,
  );
}

Uri trustedServer(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      !RegExp(r'^[a-z0-9.-]+$').hasMatch(uri.host)) {
    throw TrackIssue.rejected;
  }
  return Uri.https(uri.host);
}

extension TrackerCapabilities on Tracker {
  String? get apiHost => switch (this) {
    Tracker.aniList => 'graphql.anilist.co',
    Tracker.myAnimeList => 'api.myanimelist.net',
    Tracker.kitsu => 'kitsu.app',
    Tracker.mangaUpdates => 'api.mangaupdates.com',
    Tracker.myNovelList => null,
  };
  bool get scores => this != Tracker.mangaUpdates;
  bool get rereading =>
      this != Tracker.mangaUpdates && this != Tracker.myNovelList;
}

final class TrackingLink {
  const TrackingLink(this.title, this.last, {this.automatic = false});
  final TrackerTitle title;
  final Reading? last;
  final bool automatic;
}

final class TrackingState {
  TrackingState(this.account, Map<int, TrackingLink> links)
    : links = Map.unmodifiable(links);
  final Account account;
  final Map<int, TrackingLink> links;

  TrackingLink link(int id) => links[id] ?? (throw TrackIssue.stale);

  TrackingState change(int id, TrackingLink? link) {
    final copy = Map.of(links);
    if (link == null) {
      copy.remove(id);
    } else {
      copy[id] = link;
    }
    return TrackingState(account, copy);
  }
}

/// UI snapshots deliberately exclude account secrets and unrelated books.
final class TrackerInfo {
  const TrackerInfo(
    this.name,
    this.host,
    this.count,
    this.link,
    this.issue, {
    this.unreadable = false,
  });
  final String name;
  final String? host;
  final int count;
  final TrackingLink? link;
  final TrackIssue? issue;
  final bool unreadable;
}

abstract interface class TrackingRepository {
  Future<TrackingState?> load(Tracker tracker);
  Future<void> save(Tracker tracker, TrackingState? state);
}

typedef ProviderFor = TrackerApi Function(Tracker tracker, Uri? origin);

abstract interface class SignIn {
  String redirect(Tracker tracker);
  Future<void> register(Tracker tracker);
  Future<String?> authorize(Tracker tracker, String clientId);
  Future<String> signInWithPassword(
    Tracker tracker, {
    required String username,
    required String password,
  });
  Future<String> refreshToken(
    Tracker tracker, {
    required String refreshToken,
    String? clientId,
  });
  Future<String> exchangeCode(
    Tracker tracker, {
    required String clientId,
    required String clientSecret,
    required String code,
    required String redirectUri,
  });
  void cancel();
}
