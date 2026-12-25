part of 'app_strings.dart';

extension StudioModelsStrings on AppStrings {
  String get studioTitle => _text('studioModels.title', 'Audio & Voice Studio');
  String get studioVoices => _text('studioModels.voices', 'Voices & Engines');
  String get studioModels => _text('studioModels.models', 'Cloud Models');
  String get studioPlayback =>
      _text('studioModels.playback', 'Playback & Cache');
  String get studioHighlights =>
      _text('studioModels.highlights', 'Highlighting');
  String studioRatePitch(String rate, String pitch) =>
      _text('studioModels.ratePitch', 'Speed {0}× | Pitch {1}×', [rate, pitch]);
  String studioRate(String rate) =>
      _text('studioModels.rate', 'Speed {0}×', [rate]);
  String get studioTest => _text('studioModels.test', 'Test voice');
  String get studioPlugins => _text('studioModels.plugins', 'Voice Plugins');
  String get studioPluginHint => _text(
    'studioModels.pluginHint',
    'These IReader plugins require a compatible Gradio server. Choose a model to set it up.',
  );
  String get studioSetup => _text('studioModels.setup', 'Set up');
  String get studioPluginSetup => _text(
    'studioModels.pluginSetup',
    'NextReader cannot run the original plugin. Enter the URL, API method, ordered inputs and audio output index from your Gradio server. Use {0} for the text input. Test a sample before reading.',
    const ['{text}'],
  );
  String get studioVox =>
      _text('studioModels.vox', 'High-quality speech synthesis');
  String get studioInflect =>
      _text('studioModels.inflect', 'Compact voice model');
  String get studioFish => _text('studioModels.fish', 'Multilingual speech');
  String get studioEdge => _text('studioModels.edge', 'Microsoft Edge voices');
  String get studioBark =>
      _text('studioModels.bark', 'Generative speech from Suno');
  String get studioGradio =>
      _text('studioModels.gradio', 'Gradio TTS (Online)');
  String get studioGradioHint => _text(
    'studioModels.gradioHint',
    'Choose a Gradio server or Hugging Face Space. Turn off to return to the device voice.',
  );
  String get studioUseModel =>
      _text('studioModels.useModel', 'Select a voice model');
  String get studioScope => _text(
    'studioModels.scope',
    'Saving or selecting a model sends no text. Availability and usage limits depend on the server. Audio must be compatible WAV.',
  );
  String get studioSpaceTemplates =>
      _text('studioModels.spaceTemplates', 'Community Gradio templates');
  String get studioSpaceHint => _text(
    'studioModels.spaceHint',
    'Open a template to review its server and inputs. Public Spaces may be offline or require different settings. NextReader uses the Gradio call API and needs WAV audio.',
  );
  String get studioSpaceSpeed =>
      _text('studioModels.spaceSpeed', 'Speed (0.5–2.0)');
  String get studioManualServer => _text(
    'studio.manualServer',
    'Multilingual speech. Set up your own Gradio server.',
  );
  String get studioRetired => _text(
    'studio.retired',
    'Legacy template. Replace the retired demo address before using it.',
  );
  String get studioInstruction =>
      _text('studio.instruction', 'Voice instruction');
  String get studioInstructionHint => _text(
    'studio.instructionHint',
    'Choose a voice or describe one in up to 96 characters. This instruction goes to the voice server.',
  );
  String get studioSoft => _text('studio.soft', 'Soft female voice');
  String get studioConfident =>
      _text('studio.confident', 'Confident male voice');
  String get studioWarm => _text('studio.warm', 'Warm older voice');
  String get studioChild => _text('studio.child', 'Playful child');
  String get studioNarrator => _text('studio.narrator', 'Narrator');
}
