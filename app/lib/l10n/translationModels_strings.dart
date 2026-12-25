part of 'app_strings.dart';

extension TranslationModelsStrings on AppStrings {
  String get modelsRefresh =>
      _text('translationModels.refresh', 'Refresh models');
  String get modelsSearch => _text('translationModels.search', 'Search models');
  String get modelsAddress => _text(
    'translationModels.address',
    'Enter the server URL without credentials, query parameters or a fragment.',
  );
  String get modelsNative => _text(
    'translationModels.native',
    'Refresh these models in the native app. You can still enter a model ID manually.',
  );
  String get modelsKey => _text('translationModels.key', 'API key (required)');
  String get modelsPrivate => _text(
    'translationModels.private',
    'Request the model list from this server? Any key you enter is sent to this server for this request only. The app does not save it or send your book or prompt.',
  );
  String get modelsPublic => _text(
    'translationModels.public',
    'Request the model list from this server? Your book, prompt and API key stay on this device.',
  );
  String get modelsFailed => _text(
    'translationModels.failed',
    'Could not refresh models. You can still enter a model ID manually.',
  );
}
