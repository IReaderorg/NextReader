import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../sources/domain/source_video.dart';
import '../domain/playback_history.dart';

class EnginePlaybackHistory implements PlaybackHistory {
  final _db = EngineDatabase();
  int _epoch = 0;

  @override
  Future<PlaybackProgress?> open(
    PlaybackLease lease, {
    required bool Function() allowed,
    void Function()? onSaveFailure,
  }) async {
    final epoch = _epoch;
    bool active() => epoch == _epoch && allowed();
    if (!active()) return null;
    try {
      final path = await _db.path;
      final dir = await wasmSourcesDirectory();
      if (!active()) return null;
      final initial = await api.videoPosition(
        db: path,
        dir: dir,
        ticket: lease.address,
        incognito: false,
      );
      if (!active() || initial == null) return null;
      return _Progress(
        path,
        dir,
        lease.address,
        initial.positionMs,
        initial.revision,
        active,
        onSaveFailure,
      );
    } catch (error, stack) {
      Error.throwWithStackTrace(
        PlaybackFailure(PlaybackIssue.unavailable, error),
        stack,
      );
    }
  }

  @override
  Future<void> clear({required bool Function() approved}) async {
    try {
      final path = await _db.path;
      if (!approved()) throw 'video.permission';
      ++_epoch;
      await api.videoClearPositions(db: path, approved: true);
    } catch (error, stack) {
      Error.throwWithStackTrace(
        PlaybackFailure(PlaybackIssue.unavailable, error),
        stack,
      );
    }
  }
}

typedef _Sample = ({int position, int duration, bool ended});

/// A slow disk may have one active save and one replacement sample. Never
/// queue every seek or let a stale player overwrite a newer revision.
final class _Progress implements PlaybackProgress {
  _Progress(
    this._db,
    this._dir,
    this._ticket,
    this.resumeMs,
    this._revision,
    this._allowed,
    this._onSaveFailure,
  );
  final void Function()? _onSaveFailure;
  final String _db;
  final String _dir;
  final String _ticket;
  final bool Function() _allowed;
  @override
  final int resumeMs;
  int _revision;
  _Sample? _pending;
  Future<void>? _saving;
  bool _cancelled = false;

  @override
  void sample(int positionMs, int durationMs, bool ended) {
    if (_cancelled || !_allowed()) return;
    _pending = (position: positionMs, duration: durationMs, ended: ended);
    _saving ??= _save();
  }

  Future<void> _save() async {
    try {
      while (!_cancelled && _allowed()) {
        final next = _pending;
        if (next == null) break;
        _pending = null;
        _revision = await api.videoSavePosition(
          db: _db,
          dir: _dir,
          ticket: _ticket,
          position: wire.VideoPosition(
            revision: _revision,
            positionMs: next.position,
            durationMs: next.duration,
          ),
          ended: next.ended,
          incognito: false,
        );
      }
    } catch (_) {
      // Keep playing. A failed or conflicting write never restarts from
      // revision zero and cannot replace a second player's checkpoint.
      final report = !_cancelled && _allowed();
      cancel();
      if (report) _onSaveFailure?.call();
    } finally {
      _saving = null;
    }
  }

  @override
  Future<void> drain() async {
    await _saving;
  }

  @override
  void cancel() {
    _cancelled = true;
    _pending = null;
  }
}
