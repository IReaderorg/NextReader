part of 'app_strings.dart';

extension SpeechDiscoveryStrings on AppStrings {
  String get speechDiscovery => _text(
    'speechDiscovery.discovery',
    'Server voices and models',
  );
  String get speechServerVoices => _text(
    'speechDiscovery.serverVoices',
    'Server voices',
  );
  String get speechKokoroVoices => _text(
    'speechDiscovery.kokoroVoices',
    'Kokoro voices',
  );
  String get speechServerModels => _text(
    'speechDiscovery.serverModels',
    'Server models',
  );
  String get speechOptionalList => _text(
    'speechDiscovery.optionalList',
    'Some servers only support manual entry. A listed model may not support speech. Try a sample before reading.',
  );
  String get speechDiscoveryConsent => _text(
    'speechDiscovery.discoveryConsent',
    'Request the list from this address once. No book text, samples or profile settings will be sent.',
  );
  String get speechDiscoveryKey => _text(
    'speechDiscovery.discoveryKey',
    'Include the saved server key in this request',
  );
  String get speechFetchOptions => _text(
    'speechDiscovery.fetchOptions',
    'Get list',
  );
  String get speechNoOptions => _text(
    'speechDiscovery.noOptions',
    'No matching options',
  );
  String get speechDiscoveryFailed => _text(
    'speechDiscovery.discoveryFailed',
    'Could not load compatible options. Check the server address and access, or enter an ID manually.',
  );
  String get speechCoquiTemplate => _text(
    'speechDiscovery.coquiTemplate',
    'Use Coqui TTS settings',
  );
  String get speechCoquiSetup => _text(
    'speechDiscovery.coquiSetup',
    'For a compatible Gradio server, set text_to_speech with text and speed inputs and the first audio output. Your address stays unchanged.',
  );
}
