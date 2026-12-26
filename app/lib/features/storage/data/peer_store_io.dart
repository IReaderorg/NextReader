import 'dart:math';

import '../../../bridge/api_client_io.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/peer_sync.dart';

final PeerStore peerStore = _EnginePeerStore();

class _EnginePeerStore implements CancellablePeerStore {
  final _database = EngineDatabase();
  static final _random = Random.secure();

  Future<T> _run<T>(
    Future<T> Function(String) action, {
    String? database,
  }) async {
    try {
      return await action(database ?? await _database.path);
    } catch (error, stack) {
      final code = error.toString();
      final issue = switch (code) {
        _ when code.contains('cloud.peerInvalid') => PeerIssue.invalid,
        _ when code.contains('cloud.peerDenied') => PeerIssue.denied,
        _ when code.contains('cloud.peerBusy') => PeerIssue.busy,
        _ when code.contains('cloud.stale') => PeerIssue.stale,
        _ when code.contains('cloud.limit') => PeerIssue.limit,
        _ when code.contains('cloud.empty') => PeerIssue.empty,
        _ when code.contains('cloud.peerNetwork') => PeerIssue.network,
        _ => PeerIssue.storage,
      };
      Error.throwWithStackTrace(issue, stack);
    }
  }

  @override
  Future<List<String>> addresses({String? address, bool save = false}) =>
      _run((db) => api.peerAddresses(db: db, address: address, save: save));

  @override
  Future<List<String>> discover({required bool approved}) =>
      _run((db) => api.peerDiscover(db: db, approved: approved));

  @override
  Future<LocalOffer> start({required bool approved}) => _run((db) async {
    final offer = await api.peerStart(db: db, approved: approved);
    return (
      id: offer.id,
      code: offer.code,
      address: offer.address,
      count: offer.count,
    );
  });

  @override
  Future<bool> active(String id, {bool stop = false}) =>
      _run((db) => api.peerStatus(db: db, id: id, stop: stop));

  @override
  Future<LocalPreview> receive(
    String address,
    String code, {
    required bool approved,
  }) => _run((db) async {
    final preview = await api.peerReceive(
      db: db,
      address: address,
      code: code,
      approved: approved,
    );
    return _preview(preview);
  });

  LocalPreview _preview(wire.PeerPreview preview) => (
    id: preview.id,
    positions: [
      for (final p in preview.positions)
        (
          id: p.id,
          title: p.title,
          currentChapter: p.localChapter,
          currentProgress: p.localProgress,
          currentTime: p.localTimeMs,
          incomingChapter: p.peerChapter,
          incomingProgress: p.peerProgress,
          incomingTime: p.peerTimeMs,
        ),
    ],
    skipped: preview.skipped,
  );

  @override
  PeerReceiveRequest receiveRequest(
    String address,
    String code, {
    required bool approved,
  }) {
    final id = List.generate(
      4,
      (_) => _random.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0'),
    ).join();
    String? database;
    var stopping = false;
    var settled = false;
    Future<PeerTransferProgress?>? sample;
    final result = _run<LocalPreview?>((db) async {
      if (stopping) return null;
      database = db;
      final preview = await api.peerReceiveRequest(
        db: db,
        address: address,
        code: code,
        approved: approved,
        operationId: id,
      );
      return preview == null ? null : _preview(preview);
    }).whenComplete(() => settled = true);

    Future<PeerTransferProgress?> progress() {
      final db = database;
      if (db == null || stopping || settled) return Future.value();
      return sample ??= _run<PeerTransferProgress?>((db) async {
        final value = await api.peerReceiveProgress(
          db: db,
          operationId: id,
          cancel: false,
        );
        if (value == null || stopping || settled) return null;
        return (received: value.received, total: value.total);
      }, database: db).whenComplete(() => sample = null);
    }

    Future<void> cancel() async {
      if (stopping || settled) return;
      stopping = true;
      final db = database;
      if (db == null) return;
      try {
        await sample;
      } on PeerIssue {
        // A missed progress snapshot does not cancel the user's stop.
      }
      if (settled) return;
      await _run((db) async {
        await api.peerReceiveProgress(db: db, operationId: id, cancel: true);
      }, database: db);
    }

    return (result: result, progress: progress, cancel: cancel);
  }

  @override
  Future<void> finish(String id, List<String> selected) =>
      _run((db) => api.peerFinish(db: db, id: id, selected: selected));
}
