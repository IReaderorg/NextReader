import 'tracking.dart';

/// One serialized queue per account protects a local read-modify-write and
/// its remote counterpart. A failed request never poisons the queue.
final class ManageTracking {
  ManageTracking(this._store, this._provider, {this.onChanged});
  final TrackingRepository _store;
  final ProviderFor _provider;
  final void Function()? onChanged;
  final _queues = <Tracker, Future<void>>{};
  final _issues = <Tracker, TrackIssue>{};

  Future<T> _run<T>(Tracker tracker, Future<T> Function() operation) {
    final previous = _queues[tracker] ?? Future<void>.value();
    final request = previous.then((_) => operation());
    _queues[tracker] = request.then<void>((_) {}, onError: (Object _) {});
    return request;
  }

  Future<void> _save(Tracker tracker, TrackingState? state) async {
    await _store.save(tracker, state);
    _issues.remove(tracker);
    onChanged?.call();
  }

  Future<TrackingState> _state(Tracker tracker) async =>
      await _store.load(tracker) ?? (throw TrackIssue.stale);

  Future<Map<Tracker, TrackerInfo>> accounts([int? bookId]) async {
    final result = <Tracker, TrackerInfo>{};
    for (final tracker in Tracker.values) {
      final TrackingState? state;
      try {
        state = await _store.load(tracker);
      } on TrackIssue catch (error) {
        result[tracker] = TrackerInfo(
          '',
          null,
          0,
          null,
          error,
          unreadable: true,
        );
        continue;
      }
      if (state == null) continue;
      result[tracker] = TrackerInfo(
        state.account.name,
        state.account.origin?.host,
        state.links.length,
        state.links[bookId],
        _issues[tracker],
      );
    }
    return result;
  }

  Future<bool> isTracked(int bookId) async =>
      (await accounts(bookId)).values.any((info) => info.link != null);

  Future<void> connect(Tracker tracker, String token, {Uri? origin}) =>
      _run(tracker, () async {
        if (!validToken(token)) throw TrackIssue.credentials;
        if ((tracker == Tracker.myNovelList) != (origin != null)) {
          throw TrackIssue.rejected;
        }
        if (await _store.load(tracker) != null) throw TrackIssue.conflict;
        final account = await _provider(tracker, origin).connect(token);
        await _save(tracker, TrackingState(account, {}));
      });

  /// Replaces an existing tracker's OAuth access token while preserving all
  /// linked books on this device.
  Future<void> updateToken(Tracker tracker, String token) =>
      _run(tracker, () async {
        if (!validToken(token)) throw TrackIssue.credentials;
        final state = await _state(tracker);
        final account = await _provider(
          tracker,
          state.account.origin,
        ).connect(token);
        await _save(tracker, TrackingState(account, state.links));
      });

  Future<void> disconnect(Tracker tracker) =>
      _run(tracker, () => _save(tracker, null));

  Future<List<TrackerTitle>> search(Tracker tracker, String query) =>
      _run(tracker, () async {
        final text = query.trim();
        if (text.isEmpty || text.length > 200) throw TrackIssue.rejected;
        final account = (await _state(tracker)).account;
        return _provider(tracker, account.origin).search(account, text);
      });

  Future<void> link(Tracker tracker, int bookId, TrackerTitle title) =>
      _run(tracker, () async {
        final state = await _state(tracker);
        if (state.links.containsKey(bookId)) throw TrackIssue.conflict;
        final account = state.account;
        final entry = await _provider(
          tracker,
          account.origin,
        ).lookup(account, title.id);
        await _save(
          tracker,
          state.change(bookId, TrackingLink(title, entry?.reading)),
        );
      });

  Future<void> unlink(Tracker tracker, int bookId) => _run(tracker, () async {
    await _save(tracker, (await _state(tracker)).change(bookId, null));
  });

  Future<void> automatic(Tracker tracker, int bookId, bool active) =>
      _run(tracker, () async {
        final state = await _state(tracker);
        final link = state.link(bookId);
        if (active && link.last == null) throw TrackIssue.rejected;
        await _save(
          tracker,
          state.change(
            bookId,
            TrackingLink(link.title, link.last, automatic: active),
          ),
        );
      });

  Future<void> refresh(Tracker tracker, int bookId) => _run(tracker, () async {
    final state = await _state(tracker);
    final link = state.link(bookId);
    final account = state.account;
    final entry = await _provider(
      tracker,
      account.origin,
    ).lookup(account, link.title.id);
    await _save(
      tracker,
      state.change(
        bookId,
        TrackingLink(
          link.title,
          entry?.reading,
          automatic: link.automatic && entry != null,
        ),
      ),
    );
  });

  Future<void> send(Tracker tracker, int bookId, Reading reading) => _run(
    tracker,
    () async {
      if (reading.chapter < 0 ||
          reading.chapter > 1000000 ||
          reading.score != null &&
              (!tracker.scores || reading.score! < 1 || reading.score! > 10) ||
          !tracker.rereading && reading.status == ReadingStatus.repeating) {
        throw TrackIssue.rejected;
      }
      final state = await _state(tracker);
      final link = state.link(bookId);
      final account = state.account;
      final api = _provider(tracker, account.origin);
      final entry = await api.lookup(account, link.title.id);
      final remote = entry?.reading;
      if (remote?.chapter != link.last?.chapter ||
          remote?.status != link.last?.status ||
          remote?.score != link.last?.score) {
        throw TrackIssue.conflict;
      }
      await api.push(account, link.title.id, reading, entry);
      final saved = Reading(
        chapter: reading.chapter,
        status: reading.status,
        score: reading.score ?? remote?.score,
      );
      await _save(
        tracker,
        state.change(
          bookId,
          TrackingLink(link.title, saved, automatic: link.automatic),
        ),
      );
    },
  );

  /// This callback must never interrupt reading or replay missed work later.
  Future<void> record(
    int bookId,
    int chapter,
    int total, {
    required bool incognito,
  }) async {
    if (incognito || chapter <= 0 || chapter > total) return;
    await Future.wait(
      Tracker.values.map(
        (tracker) => _run(tracker, () async {
          try {
            final state = await _store.load(tracker);
            final link = state?.links[bookId];
            if (state == null ||
                link == null ||
                !link.automatic ||
                link.last == null ||
                chapter <= link.last!.chapter ||
                (link.title.chapters > 0 && chapter > link.title.chapters)) {
              return;
            }
            final account = state.account;
            final api = _provider(tracker, account.origin);
            final entry = await api.lookup(account, link.title.id);
            final remote = entry?.reading;
            if (remote == null ||
                chapter <= remote.chapter ||
                (remote.status != ReadingStatus.reading &&
                    remote.status != ReadingStatus.repeating)) {
              return;
            }
            await api.push(
              account,
              link.title.id,
              Reading(chapter: chapter, status: remote.status),
              entry,
            );
            final saved = Reading(
              chapter: chapter,
              status: remote.status,
              score: remote.score ?? link.last?.score,
            );
            await _save(
              tracker,
              state.change(
                bookId,
                TrackingLink(link.title, saved, automatic: true),
              ),
            );
          } catch (error) {
            _issues[tracker] = error is TrackIssue
                ? error
                : TrackIssue.unavailable;
            onChanged?.call();
          }
        }),
      ),
    );
  }
}
