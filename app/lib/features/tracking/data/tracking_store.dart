import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../platform/validated_wifi.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../platform/engine_vault.dart' show prepareTrackingAccess;
import '../domain/tracking.dart';

/// Rust owns account verification, provider protocols, links and progress.
/// The device vault is prepared only for operations using the local library.
final class EngineTrackingService
    implements TrackingService, ReviewedTrackerSync, TrackerProgressSync {
  EngineTrackingService({
    String? database,
    this.onChanged,
    this.prepare = prepareTrackingAccess,
  }) : _location = EngineDatabase(database);

  final EngineDatabase _location;
  final Future<void> Function(String) prepare;
  final void Function()? onChanged;

  TrackIssue _issue(Object error, TrackIssue fallback) {
    final code = error is StateError ? error.message : error.toString();
    const prefix = 'tracking.';
    if (!code.startsWith(prefix)) return fallback;
    return TrackIssue.values.asNameMap()[code.substring(prefix.length)] ??
        fallback;
  }

  Future<T> _run<T>(
    String operation,
    Future<T> Function(String db) action, {
    bool notify = false,
    bool vault = true,
  }) async {
    try {
      final db = await _location.path;
      if (vault) {
        try {
          await prepare(db);
        } catch (error, stack) {
          Error.throwWithStackTrace(
            TrackingFailure(
              _issue(error, TrackIssue.storage),
              operation,
              error,
            ),
            stack,
          );
        }
      }
      final result = await action(db);
      if (notify) onChanged?.call();
      return result;
    } on TrackingFailure {
      rethrow;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        TrackingFailure(
          _issue(error, TrackIssue.unavailable),
          operation,
          error,
        ),
        stack,
      );
    }
  }

  wire.Tracker _tracker(Tracker tracker) =>
      wire.Tracker.values.byName(tracker.name);

  TrackerTitle _title(wire.TrackerTitle title) =>
      TrackerTitle(title.id, title.title, chapters: title.chapters);

  Reading? _reading(wire.Reading? row) => row == null
      ? null
      : Reading(
          chapter: row.chapter,
          status: ReadingStatus.values.byName(row.status.name),
          score: row.score,
        );

  TrackingLink _link(wire.TrackingLink link) => TrackingLink(
    _title(link.title),
    _reading(link.last),
    automatic: link.automatic,
  );

  @override
  Future<List<TrackerInfo>> accounts({int? bookId}) =>
      _run('accounts', (db) async {
        final rows = await api.trackingAccounts(db: db, bookId: bookId);
        return List.unmodifiable(
          rows.map(
            (row) => TrackerInfo(
              tracker: Tracker.values.byName(row.tracker.name),
              connected: row.connected,
              name: row.name,
              host: row.host,
              count: row.count,
              link: row.link == null ? null : _link(row.link!),
              issue: row.issue == null
                  ? null
                  : TrackIssue.values.asNameMap()[row.issue!.name] ??
                        TrackIssue.unavailable,
              unreadable: row.unreadable,
              revision: row.revision,
              registration: row.registration,
              redirect: row.redirect,
              scores: row.scores,
              rereading: row.rereading,
            ),
          ),
        );
      });

  @override
  Future<String> origin(String address) =>
      _run('origin', (_) => api.trackingOrigin(address: address), vault: false);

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
  }) => _run(
    'connect',
    (db) => api.trackingConnect(
      db: db,
      input: wire.TrackingSignIn(
        tracker: _tracker(tracker),
        method: wire.TrackingMethod.values.byName(method.name),
        secret: secret,
        clientId: clientId,
        username: username,
        code: code,
        origin: origin,
        replaceRevision: replaceRevision,
      ),
    ),
    notify: true,
  );

  @override
  Future<TrackingAuthorization> authorize(
    Tracker tracker, {
    required String clientId,
    required String reply,
  }) => _run('authorize', (db) async {
    final response = await api.trackingAuthorize(
      db: db,
      tracker: _tracker(tracker),
      clientId: clientId,
      reply: reply,
    );
    return TrackingAuthorization(response.url, response.attemptId);
  });

  @override
  Future<void> finish(String attemptId) => _run(
    'finish',
    (db) => api.trackingFinish(db: db, attemptId: attemptId),
    notify: true,
    vault: false,
  );

  @override
  Future<void> cancel(String attemptId) => _run(
    'cancel',
    (db) => api.trackingCancel(db: db, attemptId: attemptId),
    vault: false,
  );

  @override
  Future<List<TrackerTitle>> search(TrackerInfo account, String query) =>
      _run('search', (db) async {
        final found = await api.trackingSearch(
          db: db,
          tracker: _tracker(account.tracker),
          revision: account.revision,
          query: query,
        );
        return List.unmodifiable(found.map(_title));
      });

  @override
  Future<void> change(
    TrackerInfo account,
    TrackingAction action, {
    int? bookId,
    TrackerTitle? title,
    bool? enabled,
    Reading? reading,
    String? reviewKey,
  }) => _run(
    action.name,
    (db) => api.trackingChange(
      db: db,
      change: wire.TrackingChange(
        tracker: _tracker(account.tracker),
        revision: account.revision,
        action: wire.TrackingAction.values.byName(action.name),
        bookId: bookId,
        enabled: enabled,
        reviewKey: reviewKey,
        title: title == null
            ? null
            : wire.TrackerTitle(
                id: title.id,
                title: title.title,
                chapters: title.chapters,
              ),
        reading: reading == null
            ? null
            : wire.Reading(
                chapter: reading.chapter,
                status: wire.ReadingStatus.values.byName(reading.status.name),
                score: reading.score,
              ),
      ),
    ),
    notify: true,
  );

  TrackedBook _book(wire.TrackingLinkedBook row) => (
    id: row.bookId,
    title: row.title,
    chapter: row.chapter,
    chapterCount: row.chapterCount,
  );

  @override
  Future<List<TrackedBook>> linked(TrackerInfo account) =>
      _run('linked', (db) async {
        final books = await api.trackingLinked(
          db: db,
          tracker: _tracker(account.tracker),
          revision: account.revision,
        );
        return books.map(_book).toList(growable: false);
      });

  @override
  Future<List<TrackerProgressItem>> reviewProgress(
    TrackerInfo account,
    List<int> bookIds,
  ) {
    final ids = List<int>.unmodifiable(bookIds);
    return _run('reviewProgress', (db) async {
      final rows = await api.trackingReviewProgress(
        db: db,
        tracker: _tracker(account.tracker),
        revision: account.revision,
        bookIds: ids,
      );
      if (rows.length != ids.length) {
        throw const TrackingFailure(
          TrackIssue.invalidResponse,
          'reviewProgress',
        );
      }
      final items = <TrackerProgressItem>[];
      for (final row in rows) {
        final key = row.book.reviewKey;
        if (row.book.bookId != ids[items.length] ||
            key == null ||
            key.length != 64) {
          throw const TrackingFailure(
            TrackIssue.invalidResponse,
            'reviewProgress',
          );
        }
        items.add((
          book: _book(row.book),
          reviewKey: key,
          title: _title(row.title),
          previous: _reading(row.previous),
          state: TrackerProgressState.values.byName(row.state.name),
        ));
      }
      return List<TrackerProgressItem>.unmodifiable(items);
    });
  }

  @override
  Future<String> sendProgress(
    Tracker tracker,
    String revision,
    TrackerProgressItem item,
  ) => _run('sendProgress', (db) async {
    final prior = item.previous;
    final next = await api.trackingSendProgress(
      db: db,
      tracker: _tracker(tracker),
      revision: revision,
      item: wire.TrackingProgressItem(
        book: wire.TrackingLinkedBook(
          bookId: item.book.id,
          title: item.book.title,
          chapter: item.book.chapter,
          chapterCount: item.book.chapterCount,
          reviewKey: item.reviewKey,
        ),
        title: wire.TrackerTitle(
          id: item.title.id,
          title: item.title.title,
          chapters: item.title.chapters,
        ),
        previous: prior == null
            ? null
            : wire.Reading(
                chapter: prior.chapter,
                status: wire.ReadingStatus.values.byName(prior.status.name),
                score: prior.score,
              ),
        state: wire.TrackingProgressState.values.byName(item.state.name),
      ),
    );
    if (next.isEmpty || next == revision) {
      throw const TrackingFailure(TrackIssue.invalidResponse, 'sendProgress');
    }
    return next;
  }, notify: true);

  @override
  Future<TrackerPolicy> syncPolicy({
    String action = 'load',
    TrackerPolicy? policy,
  }) => _run('policy', (db) async {
    final raw = await api.trackingSyncPolicy(
      db: db,
      action: action,
      enabled: policy?.enabled ?? false,
      minutes: policy?.minutes ?? 0,
      wifi: policy?.wifi ?? false,
    );
    return _policy(raw);
  }, vault: false);

  @override
  Future<TrackerPolicy> saveSyncPolicy({
    required TrackerPolicy expected,
    required TrackerPolicy policy,
  }) => _reviewed('save', expected, policy);

  @override
  Future<TrackerPolicy> clearSyncHistory({required TrackerPolicy expected}) =>
      _reviewed('clear', expected, expected);

  Future<TrackerPolicy> _reviewed(
    String action,
    TrackerPolicy expected,
    TrackerPolicy next,
  ) => _run('policy', (db) async {
    final raw = await api.trackingSyncReviewed(
      db: db,
      action: action,
      expected: wire.TrackingSyncPolicy(
        enabled: expected.enabled,
        minutes: expected.minutes,
        wifi: expected.wifi,
        history: [
          for (final event in expected.history)
            wire.TrackingSyncEvent(
              atSeconds: event.at.millisecondsSinceEpoch ~/ 1000,
              automatic: event.automatic,
              success: event.success,
            ),
        ],
      ),
      enabled: next.enabled,
      minutes: next.minutes,
      wifi: next.wifi,
    );
    return _policy(raw);
  }, vault: false);

  TrackerPolicy _policy(wire.TrackingSyncPolicy raw) => (
    enabled: raw.enabled,
    minutes: raw.minutes,
    wifi: raw.wifi,
    history: List<TrackerEvent>.unmodifiable([
      for (final event in raw.history)
        (
          at: DateTime.fromMillisecondsSinceEpoch(event.atSeconds * 1000),
          automatic: event.automatic,
          success: event.success,
        ),
    ]),
  );

  @override
  Future<void> record({
    required int bookId,
    required int chapter,
    required int total,
    required bool incognito,
  }) async {
    if (incognito) return;
    await _run(
      'record',
      (db) async => api.trackingRecordNetwork(
        db: db,
        bookId: bookId,
        chapter: chapter,
        total: total,
        incognito: incognito,
        wifiConnected: await onValidatedWifi(),
      ),
    );
  }
}
