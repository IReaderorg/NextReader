import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../sources/domain/source_video.dart';
import '../domain/offline_media.dart';
import 'engine_subtitles.dart' show EngineSubtitles;

class EngineMediaDownloads implements MediaDownloads {
  final _db = EngineDatabase();
  String? _profile;
  int _revision = 0;

  FileIssue _issue(String code) => switch (code) {
    'source.permission' || 'video.permission' => FileIssue.permission,
    'video.expired' => FileIssue.expired,
    'video.stale' => FileIssue.changed,
    'video.unsupported' => FileIssue.unsupported,
    'video.limit' => FileIssue.limit,
    'video.network' => FileIssue.network,
    'video.unavailable' => FileIssue.unavailable,
    'video.busy' => FileIssue.busy,
    _ => FileIssue.storage,
  };

  MediaFile _file(wire.OfflineMedia row, {int resumeMs = 0, int durationMs = 0}) => (
    id: row.id,
    title: row.title,
    quality: row.quality,
    format: row.format,
    audioOnly: row.audioOnly,
    state: FileState.values.byName(row.state),
    received: row.received.toInt(),
    total: row.total.toInt(),
    issue: row.issue == null ? null : _issue(row.issue!),
    subtitle: row.subtitle,
    hasTimeline: row.hasTimeline,
    resumeMs: resumeMs,
    durationMs: durationMs,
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
  Future<List<MediaFile>> list({bool includePositions = false}) => _run((dir) async {
    if (includePositions) {
      try {
        final rows = await api.offlineMediaLibrary(
          db: await _db.path, dir: dir, incognito: false,
        );
        return [
          for (final row in rows)
            _file(row.media, resumeMs: row.resumeMs, durationMs: row.durationMs),
        ];
      } catch (error) {
        // A missing progress database must not block local playback. The
        // player reopens history on selection and reports any write failure.
        if (error.toString() != 'video.storage') rethrow;
      }
    }
    return [for (final item in await api.offlineMediaList(dir: dir)) _file(item)];
  });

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
  Future<MediaFile> saveSubtitle({
    required PlaybackLease current,
    required String id,
    required int index,
    required String language,
    required bool Function() approved,
  }) {
    final request = _revision;
    return _run((dir) async {
      final allowed = request == _revision && !current.closing && approved();
      if (!allowed) throw 'video.permission';
      final row = await api.offlineMediaSaveSubtitle(
        dir: dir,
        id: id,
        ticket: current.address,
        index: index,
        language: language,
        approved: allowed,
        incognito: !allowed,
      );
      if (request != _revision || !approved()) throw 'video.permission';
      return _file(row);
    });
  }

  Future<T> _personal<T>(
    PlaybackLease lease,
    bool Function() allowed,
    Future<T> Function(String) action,
  ) {
    final request = _revision;
    bool active() => request == _revision && !lease.closing && allowed();
    return _run((dir) async {
      if (!active()) throw 'video.permission';
      final result = await action(dir);
      if (!active()) throw 'video.permission';
      return result;
    });
  }

  @override
  Future<String?> personalRevision(
    PlaybackLease current, {
    required bool Function() allowed,
  }) => _personal(current, allowed, (dir) => api.offlinePersonalRevision(
    dir: dir, ticket: current.address, incognito: false,
  ));

  @override
  Future<PersonalCaptions> loadPersonal(
    PlaybackLease current,
    String revision, {
    required bool Function() allowed,
  }) => _personal(current, allowed, (dir) async {
    final saved = await api.offlinePersonalLoad(
      dir: dir, ticket: current.address, revision: revision, incognito: false,
    );
    return (
      cues: EngineSubtitles.decodeCues(saved.cues),
      delayMs: saved.delayMs,
      translated: saved.translated,
      target: saved.target,
    );
  });

  @override
  Future<String?> savePersonal(
    PlaybackLease current, {
    required String? revision,
    required PersonalCaptions? captions,
    required bool Function() approved,
  }) => _personal(current, approved, (dir) => api.offlinePersonalSave(
    dir: dir,
    ticket: current.address,
    revision: revision,
    captions: captions == null
        ? null
        : wire.PersonalCaptions(
            cues: [
              for (final cue in captions.cues)
                wire.VideoCue(startMs: cue.startMs, endMs: cue.endMs, text: cue.text),
            ],
            delayMs: captions.delayMs,
            translated: captions.translated,
            target: captions.target,
          ),
    approved: true,
    incognito: false,
  ));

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
