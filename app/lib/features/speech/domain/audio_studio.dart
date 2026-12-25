import 'speech_server.dart';

/// IReader's built-in Gradio call contract.
const coquiStudioPreset = AudioEngineProfile(
  id: '',
  name: 'Coqui TTS (IReader)',
  server: SpeechServer(
    kind: ServerKind.gradio,
    address: 'https://kazemcodes-ireader.hf.space',
    apiName: 'text_to_speech',
    parameters: '["{text}","{studio.speed}"]',
  ),
);

/// IReader-plugins v1 Gradio manifests. The third VoxCPM input deliberately
/// leaves reference audio empty. Only the reviewed passage and controls leave.
const voxStudioPreset = AudioEngineProfile(
  id: '',
  name: 'VoxCPM TTS (Gradio)',
  server: SpeechServer(
    kind: ServerKind.gradio,
    address: 'https://openbmb-voxcpm-demo.hf.space',
    apiName: 'generate',
    parameters:
        '["{text}","{studio.instruction}",null,false,"",2.0,false,false]',
    speaker: 'A young girl with a soft, sweet voice.',
  ),
);

const inflectStudioPreset = AudioEngineProfile(
  id: '',
  name: 'Inflect Nano v1 (Gradio)',
  server: SpeechServer(
    kind: ServerKind.gradio,
    address: 'https://luigi-inflect-nano-v1-demo.hf.space',
    apiName: 'generate',
  ),
);

/// These are editable provider inputs, included verbatim in the request.
const studioVoiceInstructions = [
  'A young girl with a soft, sweet voice.',
  'A confident adult male speaker, clear and steady.',
  'A warm, gentle older woman who speaks thoughtfully and slowly.',
  'A child speaking quickly with playful energy.',
  'A neutral narrator who enunciates clearly at a moderate pace.',
];

/// Editable drafts from GradioCommunityTemplates. No saved choice, network
/// request or activation is implied by listing these public Spaces.
const legacyStudioPresets = [
  AudioEngineProfile(
    id: '',
    name: 'Edge TTS (Gradio)',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://r3gm-edge-tts.hf.space',
      apiName: 'predict',
      speaker: 'en-US-AriaNeural',
      parameters: '["{text}","{studio.voice}","{studio.speed}"]',
    ),
  ),
  AudioEngineProfile(
    id: '',
    name: 'Bark TTS (Gradio)',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://suno-bark.hf.space',
      apiName: 'predict',
      speaker: 'v2/en_speaker_6',
      parameters: '["{text}","{studio.voice}"]',
    ),
  ),
];

const communityStudioPresets = [
  AudioEngineProfile(
    id: '',
    name: 'Kokoro 82M Neural TTS',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://hexgrad-kokoro-tts.hf.space',
      apiName: 'predict',
      speaker: 'af_heart',
      parameters: '["{text}","{studio.voice}","{studio.speed}"]',
    ),
  ),
  AudioEngineProfile(
    id: '',
    name: 'XTTS v2',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://coqui-xtts.hf.space',
      apiName: 'predict',
      language: 'en',
      parameters: '["{text}","{studio.language}","{studio.speed}"]',
    ),
  ),
  AudioEngineProfile(
    id: '',
    name: 'BreezeBlue TTS 2',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://breezeblue-breeze-tts-2-demo.hf.space',
      apiName: 'voice_design',
      parameters:
          '["{text}","A clear, natural, and friendly speaking voice",4.0,42]',
    ),
  ),
  AudioEngineProfile(
    id: '',
    name: 'OmniVoice Demo',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://k2-fsa-omnivoice.hf.space',
      apiName: '_design_fn',
      language: 'Auto',
      parameters: '["{text}","{studio.language}",32,2.0,true,"{studio.speed}","Auto","Auto","Auto","Auto"]',
    ),
  ),
  AudioEngineProfile(
    id: '',
    name: 'Parler TTS Mini',
    server: SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://parler-tts-parler-tts-mini.hf.space',
      apiName: 'predict',
      parameters: '["{text}","A female speaker delivers a clear and expressive reading."]',
    ),
  ),
];

const studioVoiceChoices = {
  'https://r3gm-edge-tts.hf.space': [
    'en-US-AriaNeural',
    'en-US-GuyNeural',
    'en-US-JennyNeural',
    'en-US-ChristopherNeural',
    'en-GB-SoniaNeural',
    'en-GB-RyanNeural',
    'es-ES-ElviraNeural',
    'fr-FR-DeniseNeural',
    'de-DE-KatjaNeural',
    'ja-JP-NanamiNeural',
    'zh-CN-XiaoxiaoNeural',
  ],
  'https://suno-bark.hf.space': [
    'v2/en_speaker_6',
    'v2/en_speaker_9',
    'v2/en_speaker_0',
    'v2/en_speaker_1',
    'v2/en_speaker_2',
    'v2/en_speaker_3',
    'v2/en_speaker_4',
    'v2/en_speaker_5',
    'v2/en_speaker_7',
    'v2/en_speaker_8',
  ],
  'https://hexgrad-kokoro-tts.hf.space': [
    'af_heart',
    'af_bella',
    'af_sarah',
    'af_nicole',
    'af_sky',
    'am_adam',
    'am_michael',
    'am_george',
    'am_eric',
    'bf_emma',
    'bf_isabella',
    'bf_alice',
    'bf_lily',
    'bm_george',
    'bm_lewis',
    'bm_daniel',
  ],
};

const studioLanguageChoices = {
  'https://coqui-xtts.hf.space': [
    'en',
    'es',
    'fr',
    'de',
    'it',
    'pt',
    'pl',
    'tr',
    'ru',
    'nl',
    'cs',
    'ar',
    'zh',
    'ja',
    'ko',
    'hi',
  ],
  'https://k2-fsa-omnivoice.hf.space': [
    'Auto',
    'en',
    'zh',
    'ja',
    'ko',
    'de',
    'fr',
    'es',
  ],
};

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
