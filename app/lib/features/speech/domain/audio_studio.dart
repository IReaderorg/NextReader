import 'speech_server.dart';

final class AudioEngineProfile {
  const AudioEngineProfile({
    required this.id,
    required this.name,
    required this.server,
  });

  final String id, name;
  final SpeechServer server;
}

final class SpeechProfiles {
  const SpeechProfiles({
    required this.items,
    required this.revision,
    this.activeId,
  });

  final List<AudioEngineProfile> items;
  final String? activeId;
  final int revision;

  AudioEngineProfile? get active =>
      items.where((profile) => profile.id == activeId).firstOrNull;
}

abstract interface class AudioStudioStore {
  Future<SpeechProfiles> load();
  Future<SpeechProfiles> save(
    AudioEngineProfile profile, {
    required int expectedRevision,
  });
  Future<SpeechProfiles> delete(String id, {required int expectedRevision});
  Future<SpeechProfiles> select(String? id, {required int expectedRevision});
}
