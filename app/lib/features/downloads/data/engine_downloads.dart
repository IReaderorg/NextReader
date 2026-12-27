import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/reviewed_updates.dart';
import '../../../bridge/wire.dart' as wire;
import '../../library/domain/chapter_health.dart';
import '../../library/domain/library.dart' show ReviewedUpdate;
import '../../sources/data/wasm_backend_native.dart';
import '../../sources/domain/source.dart';
import '../domain/downloads.dart';
import '../domain/source_covers.dart';
import 'download_errors.dart';

/// Both transports return the same persisted queue snapshot. Keep wire types,
/// verification requests and engine failures out of the presentation layer.
final class EngineDownloads
    implements
        ReviewedDownloadStore,
        ReviewedChapterDownloads,
        IdleDownloadPolling,
        DownloadPacing,
        PendingDownloadIndex,
        CoverRenderer {
  EngineDownloads({
    String? database,
    String? sourceDirectory,
    NativeWasmBackend? sources,
    this._schedule,
  }) : assert(sourceDirectory == null || sources == null),
       _database = EngineDatabase(database),
       _sources = sources ?? NativeWasmBackend(directory: sourceDirectory);

  final Future<bool> Function()? _schedule;
  final EngineDatabase _database;
  final NativeWasmBackend _sources;

  @override
  Future<Uint8List?> coverPreview(Source source, Uri image) => _run(
    (db) async => api.wasmSourceCoverPreview(
      db: db,
      dir: await _sources.sourceDirectory,
      sourceId: source.id,
      expectedSha256: source.sha256,
      url: image.toString(),
    ),
  );

  Future<T> _run<T>(Future<T> Function(String db) operation) =>
      checkedDownload(() async => operation(await _database.path));

  @override
  Future<int> delay() => _run((db) => api.downloadsDelay(db: db));

  @override
  Future<void> setDelay({required int expected, required int milliseconds}) =>
      _run(
        (db) => api.downloadsSetDelay(
          db: db,
          expected: expected,
          milliseconds: milliseconds,
        ),
      );

  DownloadSnapshot _map(wire.DownloadQueue snapshot) {
    final challenge = snapshot.challenge;
    return DownloadSnapshot(
      revision: snapshot.revision,
      wakeAfterMs: snapshot.wakeAfterMs,
      jobs: List.unmodifiable([
        for (final job in snapshot.jobs)
          DownloadJob(
            bookId: job.bookId,
            title: job.title,
            total: job.total,
            completed: job.completed,
            lastChapterBytesPerSecond: job.lastChapterBytesPerSecond,
            state: DownloadState.values.byName(job.state.name),
            failure: job.failure == null
                ? null
                : DownloadFailure.values.byName(job.failure!.name),
          ),
      ]),
      verification: challenge == null
          ? null
          : DownloadVerification(challenge.bookId, () => _verify(challenge)),
    );
  }

  Future<DownloadSnapshot> _verify(wire.DownloadChallenge challenge) => _run((
    db,
  ) async {
    if (!kIsWeb) {
      try {
        await _sources.verifyChallenge(challenge.sourceId, challenge.request);
      } catch (_, stack) {
        Error.throwWithStackTrace(
          const DownloadException(DownloadIssue.verification),
          stack,
        );
      }
    }
    // The web server owns its WebView. Both transports validate the
    // expected attempt before resuming, including after a late solution.
    return _map(await api.downloadsVerify(db: db, expected: challenge));
  });

  @override
  Future<DownloadSnapshot> load() =>
      _run((db) async => _map(await api.downloadsLoad(db: db)));

  @override
  Future<DownloadSnapshot?> poll(int revision) => _run((db) async {
    final next = await api.downloadsPoll(db: db, revision: revision);
    return next == null ? null : _map(next);
  });

  @override
  Future<Set<int>> pendingChapters(int bookId) => _run(
    (db) async =>
        (await api.downloadsPendingChapters(db: db, bookId: bookId)).toSet(),
  );

  @override
  Future<DownloadSnapshot> add(int bookId, List<int> chapters) => _run(
    (db) async => _map(
      await api.downloadsAdd(db: db, bookId: bookId, chapters: chapters),
    ),
  );

  @override
  Future<DownloadSnapshot> queueReviewedUpdates(List<ReviewedUpdate> entries) =>
      _run(
        (db) async => _map(
          await api.queueReviewedUpdates(
            db: db,
            entries: reviewedUpdateRows(entries),
          ),
        ),
      );

  @override
  Future<String> reviewDownloadEviction(
    int bookId,
    List<int> chapters,
    String readRevision,
  ) => _run(
    (db) => api.reviewDownloadEviction(
      db: db,
      bookId: bookId,
      chapters: chapters,
      readRevision: readRevision,
    ),
  );

  @override
  Future<DownloadSnapshot> evictReviewedDownloads(
    int bookId,
    List<int> chapters,
    String review,
  ) => _run(
    (db) async => _map(
      await api.evictReviewedDownloads(
        db: db,
        bookId: bookId,
        chapters: chapters,
        review: review,
      ),
    ),
  );

  @override
  Future<DownloadSnapshot> repair(
    int bookId,
    List<ChapterHealthRepair> chapters,
  ) => _run(
    (db) async => _map(
      await api.downloadsRepair(
        db: db,
        bookId: bookId,
        chapters: [for (final chapter in chapters) chapter.index],
        tokens: [for (final chapter in chapters) chapter.token],
      ),
    ),
  );

  @override
  Future<DownloadSelection> addBooks(
    List<int> bookIds, {
    required bool unreadOnly,
  }) => _run((db) async {
    final result = await api.downloadsAddBooks(
      db: db,
      bookIds: bookIds,
      unreadOnly: unreadOnly,
    );
    return (
      queue: _map(result.queue),
      selected: result.selected,
      failed: result.failed,
    );
  });

  @override
  Future<DownloadSnapshot> exclude(int bookId, List<int> chapters) => _run(
    (db) async => _map(
      await api.downloadsExclude(db: db, bookId: bookId, chapters: chapters),
    ),
  );

  @override
  Future<DownloadSnapshot> control(DownloadAction operation, {int? bookId}) =>
      _run(
        (db) async => _map(
          await api.downloadsControl(
            db: db,
            operation: wire.DownloadAction.values.byName(operation.name),
            bookId: bookId,
          ),
        ),
      );

  @override
  Future<List<String>?> reviewControls({
    required int revision,
    required List<int> bookIds,
  }) => _run<List<String>?>(
    (db) => api.downloadsReviewControls(
      db: db,
      revision: revision,
      bookIds: Uint32List.fromList(bookIds),
    ),
  );

  @override
  Future<DownloadSnapshot> controlReviewed(
    DownloadAction operation, {
    required int bookId,
    required String review,
  }) => _run(
    (db) async => _map(
      await api.downloadsControlReviewed(
        db: db,
        operation: wire.DownloadAction.values.byName(operation.name),
        bookId: bookId,
        review: review,
      ),
    ),
  );

  @override
  Future<DownloadSnapshot> clearReviewed({required int revision}) => _run(
    (db) async =>
        _map(await api.downloadsClearReviewed(db: db, revision: revision)),
  );

  @override
  Future<DownloadSnapshot> work() => _run((db) async {
    if (await _schedule?.call() == true) {
      return _map(await api.downloadsLoad(db: db));
    }
    return _map(
      await api.downloadsWork(db: db, dir: await _sources.sourceDirectory),
    );
  });
}
