import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../sources/domain/source_video.dart';
import '../domain/offline_media.dart';

class EngineMediaDownloads implements MediaDownloads {
  String? _profile;
  int _revision = 0;

  FileIssue _issue(String code) => switch (code) {
    'source.permission' || 'video.permission' => FileIssue.permission,
    'video.expired' => FileIssue.expired,
    'video.stale' => FileIssue.changed,
    'video.unsupported' => FileIssue.unsupported,
    'video.limit' => FileIssue.limit,
    'video.network' => FileIssue.network,
    'video.busy' => FileIssue.busy,
    _ => FileIssue.storage,
  };

  MediaFile _file(wire.OfflineMedia row) => (
    id: row.id,
    title: row.title,
    quality: row.quality,
    format: row.format,
    audioOnly: row.audioOnly,
    state: FileState.values.byName(row.state),
    received: row.received.toInt(),
    total: row.total.toInt(),
    issue: row.issue == null ? null : _issue(row.issue!),
  );

  Future<T> _run<T>(Future<T> Function(String) action) async {
    try {
      await ensureEngine();
      return await action(_profile ??= await wasmSourcesDirectory());
    } catch (error, stack) {
      Error.throwWithStackTrace(OfflineMediaError(_issue(error.toString()), error), stack);
    }
  }

  @override
  Future<List<MediaFile>> list() => _run((dir) async => [
    for (final item in await api.offlineMediaList(dir: dir)) _file(item),
  ]);

  @override
  Future<MediaFile?> matching(PlaybackLease current) => _run((dir) async {
    final row = await api.offlineMediaMatching(dir: dir, ticket: current.address);
    return row == null ? null : _file(row);
  });

  @override
  Future<MediaFile> save({
    required PlaybackLease current,
    required String title,
    required String? resumeId,
    required bool Function() approved,
  }) {
    final request = _revision;
    return _run((dir) async {
      final allowed = request == _revision && approved();
      if (!allowed) throw 'video.permission';
      final row = resumeId == null
          ? await api.offlineMediaStart(
              dir: dir,
              ticket: current.address,
              title: title,
              approved: allowed,
              incognito: !allowed,
            )
          : await api.offlineMediaResume(
              dir: dir,
              id: resumeId,
              ticket: current.address,
              approved: allowed,
              incognito: !allowed,
            );
      if (request != _revision || !approved()) {
        await api.offlineMediaPause(dir: dir, id: row.id);
        throw 'video.permission';
      }
      return _file(row);
    });
  }

  @override
  Future<void> pause(String id) =>
      _run((dir) => api.offlineMediaPause(dir: dir, id: id));

  @override
  Future<void> remove(String id) =>
      _run((dir) => api.offlineMediaRemove(dir: dir, id: id));

  @override
  Future<void> suspend() async {
    _revision++;
    if (_profile != null) {
      await _run((dir) => api.offlineMediaSuspend(dir: dir));
    }
  }

  @override
  Future<PlaybackLease> play(String id) => _run((dir) async {
    final ticket = await api.offlineMediaPlay(dir: dir, id: id);
    return PlaybackLease(ticket, () => api.closeVideo(ticket: ticket));
  });
}
