enum TrackIssue {
  unavailable,
  credentials,
  busy,
  rejected,
  invalidResponse,
  storage,
  stale,
  conflict,
  pending,
}

final class TrackingFailure implements Exception {
  const TrackingFailure(this.issue, this.operation, [this.cause]);
  final TrackIssue issue;
  final String operation;
  final Object? cause;
}

enum Tracker { aniList, myAnimeList, kitsu, mangaUpdates, myNovelList }

enum ReadingStatus { reading, complete, hold, dropped, planned, repeating }

enum TrackingMethod { token, kitsuPassword, aniListCode, refresh }

enum TrackingAction { disconnect, link, unlink, automatic, refresh, send }

typedef TrackedBook = ({int id, String title, int chapter, int chapterCount});

enum TrackerProgressState {
  ready,
  missing,
  inactive,
  notAhead,
  beyondTotal,
  shared,
}

/// Immutable progress proposal for a linked book and its stored tracker entry.
typedef TrackerProgressItem = ({
  TrackedBook book,
  String reviewKey,
  TrackerTitle title,
  Reading? previous,
  TrackerProgressState state,
});

abstract interface class TrackerProgressSync {
  Future<List<TrackerProgressItem>> reviewProgress(
    TrackerInfo account,
    List<int> bookIds,
  );

  /// Returns the account revision committed by this operation. An intervening
  /// account change invalidates all remaining steps of the review.
  Future<String> sendProgress(
    Tracker tracker,
    String revision,
    TrackerProgressItem item,
  );
}

typedef TrackerEvent = ({DateTime at, bool automatic, bool success});
typedef TrackerPolicy = ({
  bool enabled,
  bool wifi,
  int minutes,
  List<TrackerEvent> history,
});

abstract interface class TrackerSync {
  Future<List<TrackedBook>> linked(TrackerInfo account);
  Future<TrackerPolicy> syncPolicy({
    String action = 'load',
    TrackerPolicy? policy,
  });
}

/// Compare the displayed settings or history inside the write transaction.
/// A policy edit must not replace attempts logged since the review.
abstract interface class ReviewedTrackerSync implements TrackerSync {
  Future<TrackerPolicy> saveSyncPolicy({
    required TrackerPolicy expected,
    required TrackerPolicy policy,
  });
  Future<TrackerPolicy> clearSyncHistory({required TrackerPolicy expected});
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

  /// A missing score preserves the online rating.
  final int? score;
}

final class TrackingLink {
  const TrackingLink(this.title, this.last, {this.automatic = false});
  final TrackerTitle title;
  final Reading? last;
  final bool automatic;
}

/// A provider row contains only the requested book's link. Disconnected
/// providers still supply their supported operations and browser settings.
final class TrackerInfo {
  const TrackerInfo({
    required this.tracker,
    required this.connected,
    required this.name,
    required this.count,
    required this.revision,
    required this.scores,
    required this.rereading,
    this.host,
    this.link,
    this.issue,
    this.unreadable = false,
    this.registration,
    this.redirect,
  });
  final Tracker tracker;
  final bool connected, unreadable, scores, rereading;
  final String name, revision;
  final int count;
  final String? host, registration, redirect;
  final TrackingLink? link;
  final TrackIssue? issue;
}

final class TrackingAuthorization {
  const TrackingAuthorization(this.url, this.attemptId);
  final String url;
  final String? attemptId;
}

/// A one-way sign-in operation. No account secret is returned to the caller.
abstract interface class TrackingService {
  Future<List<TrackerInfo>> accounts({int? bookId});
  Future<String> origin(String address);
  Future<void> connect(
    Tracker tracker,
    TrackingMethod method, {
    required String secret,
    String clientId = '',
    String username = '',
    String code = '',
    String? origin,
    String? replaceRevision,
  });
  Future<TrackingAuthorization> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  });
  Future<void> finish(String attemptId);
  Future<void> cancel(String attemptId);
  Future<List<TrackerTitle>> search(TrackerInfo account, String query);
  Future<void> change(
    TrackerInfo account,
    TrackingAction action, {
    int? bookId,
    TrackerTitle? title,
    bool? enabled,
    Reading? reading,
    String? reviewKey,
  });
  Future<void> record({
    required int bookId,
    required int chapter,
    required int total,
    required bool incognito,
  });
}

/// The platform opens URLs supplied by the engine. A completed browser
/// authorization connects the account without exposing an access token.
abstract interface class TrackerBrowser {
  Future<void> register(String address);
  Future<bool> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  });
  void cancel();
}
