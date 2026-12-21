import 'speech_server.dart';

/// IReader's built-in Gradio call contract. The other engines require
/// separately supplied deployments with their own input signatures.
const coquiStudioPreset = AudioEngineProfile(
  id: '',
  name: 'Coqui TTS (IReader)',
  server: SpeechServer(
    kind: ServerKind.gradio,
    address: 'https://kazemcodes-ireader.hf.space',
    apiName: 'text_to_speech',
    parameters: '["{text}",1.0]',
  ),
);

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
