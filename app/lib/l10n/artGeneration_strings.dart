part of 'app_strings.dart';

extension ArtGenerationStrings on AppStrings {
  String get artGenerate => _text(
    'artGeneration.generate',
    'Generate artwork',
  );
  String get artReview => _text(
    'artGeneration.review',
    'Review image request',
  );
  String get artEndpoint => _text(
    'artGeneration.endpoint',
    'Enter the full OpenAI-compatible HTTPS endpoint ending in /v1/images/generations or /images/generations. Local servers can use HTTP at 127.0.0.1 or [::1]. The server must return b64_json.',
  );
  String get artConsent => _text(
    'artGeneration.consent',
    'Send this exact prompt and model to the server below? The provider may retain the text and charge for the request. Nothing is published automatically.',
  );
  String get artKeyUse => _text(
    'artGeneration.keyUse',
    'Include the API key for this request only. It will not be saved.',
  );
  String get artWeb => _text(
    'artGeneration.web',
    'On the web the app host sends requests. Only servers without keys are supported.',
  );
  String get artPreview => _text(
    'artGeneration.preview',
    'Artwork preview',
  );
  String get artLocal => _text(
    'artGeneration.local',
    'Preview only. This image has not been saved or posted.',
  );
  String get artUse => _text(
    'artGeneration.use',
    'Use this image',
  );
  String get artInvalid => _text(
    'artGeneration.invalid',
    'Check the full endpoint, model, prompt and optional key. Keys require HTTPS.',
  );
  String get artFailed => _text(
    'artGeneration.failed',
    'The server could not complete generation. Check the endpoint, model and access before trying again.',
  );
  String get artBusy => _text(
    'artGeneration.busy',
    'Another image request is running. Please wait.',
  );
  String get artInvalidImage => _text(
    'artGeneration.invalidImage',
    'Expected one PNG or JPEG up to 4 MiB in b64_json. Remote image links cannot be used.',
  );
  String get artCancelled => _text(
    'artGeneration.cancelled',
    'Stopped waiting. The provider may still process the request.',
  );
  String get artSaveHint => _text(
    'artGeneration.saveHint',
    'Save this image as a PNG file? The prompt is not included.',
  );
  String get artSaved => _text(
    'artGeneration.saved',
    'Image saved',
  );
  String get artSaveFailed => _text(
    'artGeneration.saveFailed',
    'Could not save this image.',
  );
}
