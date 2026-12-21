import '../../../bridge/api_client_io.dart' as api;
import '../../../bridge/engine.dart';
import '../domain/peer_sync.dart';

final PeerStore? peerStore = _EnginePeerStore();

class _EnginePeerStore implements PeerStore {
  final _database = EngineDatabase();

  Future<T> _run<T>(Future<T> Function(String) action) async {
    try {
      return await action(await _database.path);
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
    return (id: offer.id, code: offer.code, address: offer.address, count: offer.count);
  });

  @override
  Future<bool> active(String id, {bool stop = false}) =>
      _run((db) => api.peerStatus(db: db, id: id, stop: stop));

  @override
  Future<LocalPreview> receive(String address, String code, {required bool approved}) =>
      _run((db) async {
        final preview = await api.peerReceive(
          db: db, address: address, code: code, approved: approved,
        );
        return (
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
      });

  @override
  Future<void> finish(String id, List<String> selected) =>
      _run((db) => api.peerFinish(db: db, id: id, selected: selected));
}
