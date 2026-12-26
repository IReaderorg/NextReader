import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../sources/domain/source_video.dart';
import '../domain/offline_media.dart';
import 'engine_subtitles.dart' show EngineSubtitles;

class EngineMediaDownloads implements EpisodeDownloads, CaptionDownloads {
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
    'video.duplicateCaption' => FileIssue.duplicateCaption,
    _ => FileIssue.storage,
  };

  MediaFile _file(
    wire.OfflineMedia row, {
    int resumeMs = 0,
    int durationMs = 0,
  }) => (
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
      Error.throwWithStackTrace(
        OfflineMediaError(_issue(error.toString()), error),
        stack,
      );
    }
  }

  @override
  Future<List<MediaFile>> list({bool includePositions = false}) async {
    if (includePositions) return (await library(includePositions: true)).files;
    return _run(
      (dir) async => [
        for (final item in await api.offlineMediaList(dir: dir)) _file(item),
      ],
    );
  }

  @override
  Future<MediaLibrary> library({required bool includePositions}) =>
      _run<MediaLibrary>((dir) async {
        try {
          final rows = await api.offlineMediaLibrary(
            db: await _db.path,
            dir: dir,
            incognito: !includePositions,
          );
          return (
            files: [
              for (final row in rows)
                _file(
                  row.media,
                  resumeMs: row.resumeMs,
                  durationMs: row.durationMs,
                ),
            ],
            details: {
              for (final row in rows)
                if (row.details case final info?)
                  row.media.id: (
                    episode: (
                      workTitle: info.episode.workTitle,
                      season: info.episode.season,
                      episode: info.episode.episode,
                    ),
                    language: info.language,
                    edition: info.edition,
                    codec: info.codec,
                    resolution: info.resolution,
                  ),
            },
          );
        } catch (error) {
          // A missing progress database must not block local playback. The
          // player reopens history on selection and reports any write failure.
          if (error.toString() != 'video.storage') rethrow;
          return (
            files: [
              for (final item in await api.offlineMediaList(dir: dir))
                _file(item),
            ],
            details: const <String, OfflineEdition>{},
          );
        }
      });

  @override
  Future<MediaFile?> matching(PlaybackLease current) => _run((dir) async {
    final row = await api.offlineMediaMatching(
      dir: dir,
      ticket: current.address,
    );
    return row == null ? null : _file(row);
  });

  @override
  Future<MediaFile> saveEpisode({
    required PlaybackLease current,
    required String title,
    required OfflineEpisode episode,
    required bool Function() approved,
  }) => _save(current, title, approved, episode: episode);

  @override
  Future<MediaFile> save({
    required PlaybackLease current,
    required String title,
    required String? resumeId,
    required bool Function() approved,
  }) => _save(current, title, approved, resumeId: resumeId);

  Future<MediaFile> _save(
    PlaybackLease current,
    String title,
    bool Function() approved, {
    OfflineEpisode? episode,
    String? resumeId,
  }) {
    final request = _revision;
    bool authorized() => request == _revision && !current.closing && approved();
    return _run((dir) async {
      if (!authorized()) throw 'video.permission';
      final wire.OfflineMedia row;
      if (resumeId != null) {
        row = await api.offlineMediaResume(
          dir: dir,
          id: resumeId,
          ticket: current.address,
          approved: true,
          incognito: false,
        );
      } else if (episode != null) {
        row = await api.offlineMediaStartEpisode(
          dir: dir,
          ticket: current.address,
          title: title,
          approved: true,
          incognito: false,
          episode: wire.OfflineEpisode(
            workTitle: episode.workTitle,
            season: episode.season,
            episode: episode.episode,
          ),
        );
      } else {
        row = await api.offlineMediaStart(
          dir: dir,
          ticket: current.address,
          title: title,
          approved: true,
          incognito: false,
        );
      }
      if (!authorized()) {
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

  Future<T> _withAccess<T>(
    PlaybackLease? lease,
    bool Function() allowed,
    Future<T> Function(String) action,
  ) {
    final request = _revision;
    bool active() =>
        request == _revision && lease?.closing != true && allowed();
    return _run((dir) async {
      if (!active()) throw 'video.permission';
      final result = await action(dir);
      if (!active()) throw 'video.permission';
      return result;
    });
  }

  SavedCaptionList _captionList(wire.OfflineCaptionList list) =>
      (languages: List.unmodifiable(list.languages), revision: list.revision);

  @override
  Future<SavedCaptionList?> captionList(String id, {PlaybackLease? ticket}) =>
      _withAccess(ticket, () => true, (dir) async {
        final list = await api.offlineMediaCaptions(
          dir: dir,
          id: id,
          ticket: ticket?.address,
          incognito: false,
        );
        return list == null ? null : _captionList(list);
      });

  @override
  Future<SavedCaptionList> saveCaption({
    required PlaybackLease current,
    required String id,
    required int index,
    required String language,
    required String revision,
    required int? replace,
    required bool Function() approved,
  }) => _withAccess(current, approved, (dir) async {
    return _captionList(
      await api.offlineMediaSaveCaption(
        dir: dir,
        id: id,
        request: wire.OfflineCaptionSave(
          ticket: current.address,
          index: index,
          language: language,
          revision: revision,
          replace: replace,
        ),
        approved: true,
        incognito: false,
      ),
    );
  });

  @override
  Future<SavedCaptionList> removeCaption({
    required String id,
    required int index,
    required String revision,
    required bool Function() approved,
  }) => _withAccess(null, approved, (dir) async {
    return _captionList(
      await api.offlineMediaRemoveCaption(
        dir: dir,
        id: id,
        index: index,
        revision: revision,
        approved: true,
        incognito: false,
      ),
    );
  });

  @override
  Future<String?> personalRevision(
    PlaybackLease current, {
    required bool Function() allowed,
  }) => _withAccess(
    current,
    allowed,
    (dir) => api.offlinePersonalRevision(
      dir: dir,
      ticket: current.address,
      incognito: false,
    ),
  );

  @override
  Future<PersonalCaptions> loadPersonal(
    PlaybackLease current,
    String revision, {
    required bool Function() allowed,
  }) => _withAccess(current, allowed, (dir) async {
    final saved = await api.offlinePersonalLoad(
      dir: dir,
      ticket: current.address,
      revision: revision,
      incognito: false,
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
  }) => _withAccess(
    current,
    approved,
    (dir) => api.offlinePersonalSave(
      dir: dir,
      ticket: current.address,
      revision: revision,
      captions: captions == null
          ? null
          : wire.PersonalCaptions(
              cues: [
                for (final cue in captions.cues)
                  wire.VideoCue(
                    startMs: cue.startMs,
                    endMs: cue.endMs,
                    text: cue.text,
                  ),
              ],
              delayMs: captions.delayMs,
              translated: captions.translated,
              target: captions.target,
            ),
      approved: true,
      incognito: false,
    ),
  );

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
