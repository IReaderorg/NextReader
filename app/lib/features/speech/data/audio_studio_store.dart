import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/audio_studio.dart';
import 'speech_bridge.dart';

final class EngineAudioStudioStore implements AudioStudioStore {
  EngineAudioStudioStore({String? database})
    : _location = EngineDatabase(database);

  final EngineDatabase _location;

  Future<SpeechProfiles> _run(
    String operation,
    Future<wire.SpeechProfiles> Function(String) action,
  ) => speechCall(operation, () async {
    final result = await action(await _location.path);
    return SpeechProfiles(
      items: List.unmodifiable(
        result.items.map(
          (profile) => AudioEngineProfile(
            id: profile.id,
            name: profile.name,
            server: decodeSpeechServer(profile.server),
          ),
        ),
      ),
      activeId: result.activeId,
      revision: result.revision,
    );
  });

  @override
  Future<SpeechProfiles> load() =>
      _run('load', (db) => api.speechProfilesLoad(dbPath: db));

  @override
  Future<SpeechProfiles> save(
    AudioEngineProfile profile, {
    required int expectedRevision,
  }) => _run(
    'save',
    (db) => api.speechProfileSave(
      dbPath: db,
      profile: wire.SpeechProfile(
        id: profile.id,
        name: profile.name,
        server: encodeSpeechServer(profile.server),
      ),
      expectedRevision: expectedRevision,
    ),
  );

  @override
  Future<SpeechProfiles> delete(String id, {required int expectedRevision}) =>
      _run(
        'delete',
        (db) => api.speechProfileDelete(
          dbPath: db,
          id: id,
          expectedRevision: expectedRevision,
        ),
      );

  @override
  Future<SpeechProfiles> select(String? id, {required int expectedRevision}) =>
      _run(
        'select',
        (db) => api.speechProfileSelect(
          dbPath: db,
          id: id,
          expectedRevision: expectedRevision,
        ),
      );
}
